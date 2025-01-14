module main

import os
import readline as rl

const hl_bin = '/usr/bin/highlight'
const endtag = '<endtag/>'

fn main() {
	mut p := os.new_process(hl_bin)
	p.set_args(['--service-mode', '--out-format', 'xterm256', '--fragment'])
	p.set_redirect_stdio()
	p.run()

	outer: for {
		filename := rl.read_line('Enter the file path:')!
		if filename == 'exit' {
			return
		}
		p.stdin_write('eof=\x01;tag=' + endtag + ';syntax=' + 'vlang' + '\n')

		for line in os.read_lines(filename)! {
			p.stdin_write(line + '\n')
		}
		p.stdin_write('\n\x01\n')

		// read highlight output
		inner: for {
			result := p.stdout_read()
			if result.contains(endtag) {
				break inner
			} else {
				print(result)
			}
		}
	}
}
