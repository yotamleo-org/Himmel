package chain

import (
	"errors"
	"io"
	"os/exec"
	"runtime"
	"sync"
	"syscall"
	"time"
	"unsafe"
)

const endedText = 20 * time.Millisecond

var (
	errEnding = errors.New("the program is ending")

	gate   sync.RWMutex
	live   sync.Map
	ending = make(chan struct{})

	kill = syscall.Kill
)

// process is a check that runs, or that has ended and is not collected yet.
// Until collect the system gives its number to nobody else, so every signal to
// its group comes before that.
type process struct {
	cmd     *exec.Cmd
	pid     int
	out     *outputs
	pipes   []io.Closer
	written chan struct{} // both outputs are closed
	ended   chan syscall.WaitStatus
}

func launch(bash, script string, input []byte, env []string) (*process, error) {
	cmd := exec.Command(bash, script) //nolint:gosec // G204: bash is ResolveBash's absolute interpreter and script a member the dispatcher verified.
	cmd.Env = env
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	stdin, inErr := cmd.StdinPipe()
	stdout, outErr := cmd.StdoutPipe()
	stderr, errErr := cmd.StderrPipe()
	if err := errors.Join(inErr, outErr, errErr); err != nil {
		return nil, err
	}
	if err := begin(cmd); err != nil {
		return nil, err
	}
	p := &process{cmd: cmd, pid: cmd.Process.Pid, out: &outputs{overflow: make(chan struct{})}, pipes: []io.Closer{stdin, stdout, stderr},
		written: make(chan struct{}), ended: make(chan syscall.WaitStatus, 1)}
	go func() {
		_, _ = stdin.Write(input)
		_ = stdin.Close()
	}()
	var copies sync.WaitGroup
	for i, from := range []io.Reader{stdout, stderr} {
		copies.Add(1)
		go func() {
			defer copies.Done()
			_, _ = io.Copy(stream{p.out, i}, from)
		}()
	}
	go func() {
		copies.Wait()
		close(p.written)
	}()
	go func() { p.ended <- awaitEnd(p.pid) }()
	return p, nil
}

func begin(cmd *exec.Cmd) error {
	gate.RLock()
	defer gate.RUnlock()
	select {
	case <-ending:
		return errEnding
	default:
	}
	err := cmd.Start()
	if err == nil {
		live.Store(cmd.Process.Pid, nil)
	}
	return err
}

func (p *process) closePipes() {
	for _, pipe := range p.pipes {
		_ = pipe.Close()
	}
}

// collect gives an ended check's number back. It leaves the live set in the
// same step, so End never signals a number that may be somebody else's.
func (p *process) collect() {
	gate.Lock()
	defer gate.Unlock()
	_, _ = p.cmd.Process.Wait()
	live.Delete(p.pid)
}

const (
	waitForPid = 1 // P_PID
	exitedCode = 1 // CLD_EXITED; 2 and 3 are the ends by a signal
	dumpedCode = 3 // CLD_DUMPED
)

// awaitEnd waits for a child's end without collecting it. Darwin also reports
// a stopped child, which has not ended.
func awaitEnd(pid int) syscall.WaitStatus {
	statusAt := 6
	if runtime.GOOS == "darwin" {
		statusAt = 5
	}
	for {
		// siginfo_t: signo, errno, code, on Linux a gap, pid, uid, status
		var info [32]int32
		_, _, errno := syscall.Syscall6(syscall.SYS_WAITID, waitForPid, uintptr(pid), uintptr(unsafe.Pointer(&info)), syscall.WEXITED|syscall.WNOWAIT, 0, 0) //nolint:gosec // G103: the os package keeps this call to itself; siginfo_t has 128 bytes.
		switch code := info[2]; {
		case errno == syscall.EINTR:
		case errno != 0:
			return syscall.WaitStatus(syscall.SIGKILL) // not known to have ended: a crash, whose group is killed
		case code == exitedCode:
			return syscall.WaitStatus(info[statusAt]&0xff) << 8
		case code > exitedCode && code <= dumpedCode:
			return syscall.WaitStatus(info[statusAt] & 0x7f)
		default:
			time.Sleep(endedText)
		}
	}
}

// Ended reports whether End was called.
func Ended() bool {
	select {
	case <-ending:
		return true
	default:
		return false
	}
}

// End kills the groups of the running checks. No check starts once it returns.
func End() {
	gate.Lock()
	defer gate.Unlock()
	select {
	case <-ending:
	default:
		close(ending)
	}
	live.Range(func(pid, _ any) bool {
		_ = killGroup(pid.(int))
		return true
	})
}
