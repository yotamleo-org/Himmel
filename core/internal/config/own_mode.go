package config

var ownMode = map[string]bool{
	"block-rogue-claude-schedule.sh": true,
	"block-subagent-park.sh":         true,
	"guard-chief-dispatch.sh":        true,
	"guard-worker-wakeup.sh":         true,
}

func ReadsOwnMode(script string) bool { return ownMode[script] }
