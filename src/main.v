module main

import os
import readline as rl
import strings
import time

const hl_bin = '/usr/bin/highlight'
const endtag = '<endtag/>'

fn main() {
	mut p := os.new_process(hl_bin)
	p.set_args(['--service-mode', '--out-format', 'xterm256', '--fragment'])
	p.set_redirect_stdio()
	p.run()

	outer: for {
		filename := rl.read_line('Enter the file path:')!
		sw := time.new_stopwatch()
		if filename == 'exit' {
			return
		}
		p.stdin_write('eof=\x01;tag=' + endtag + ';syntax=' + 'vlang' + '\n')

		// p.stdin_write(os.read_file(filename)! + '\n')
		p.stdin_write(os.read_file(filename)!)
		p.stdin_write('\n\x01\n')

		mut bl := strings.new_builder(512)

		for {
			result := p.stdout_read()
			// if result.len > 0 {
			bl.write_string(result)
			if result.ends_with(endtag + '\n') {
				print(bl[0..bl.len - 11].str())
				println('Greeting the world took: ${sw.elapsed().milliseconds()}ms')
				continue outer
			}
			// }
		}
	}
}
