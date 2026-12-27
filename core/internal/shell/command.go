package shell

import "mvdan.cc/sh/v3/syntax"

// ModelCommand is Model for a caller that decides alone whether HOME is known:
// text that names HOME does not taint it.
func ModelCommand(file *syntax.File, env Env) ([]Statement, error) {
	m := model{Env: env}
	if err := m.inspect(file); err != nil {
		return nil, err
	}
	m.Env = env
	return m.statements(file.Stmts), nil
}
