module main

import os
import readline as rl
import strings
// import time
import db.sqlite
import net.unix
import term

const hl_bin = '/usr/bin/highlight'
const endtag = '<endtag/>'
const socket_path = '/tmp/preview_server.sock'
const dbpath = os.home_dir() + '/repos/sniploc-bulma-carton/src/db/dbase.sqlite'

const synmap = {
	'php':             'php'
	'javascript':      'javascript'
	'html':            'html'
	'css':             'css'
	'python':          'py'
	'plaintext':       'txt'
	'sql':             'sql'
	'xml':             'xml'
	'sh':              'shellscript'
	'json':            'json'
	'c':               'c'
	'perl':            'perl'
	'nginx':           'nginx'
	'markdown':        'markdown'
	'cpp':             'cpp'
	'dockerfile':      'dockerfile'
	'yaml':            'yaml'
	'vim':             'vimscript'
	'inode/directory': 'txt'
	'go':              'go'
	'kotlin':          'kotlin'
	'makefile':        'makefile'
	'qml':             'qml'
	'rust':            'rust'
	'typescript':      'typescript'
	'ini':             'ini'
	'lua':             'lua'
	'vlang':           'vlang'
}

fn main() {
	// Run highlight in service-mode
	mut p := os.new_process(hl_bin)
	p.set_args(['--service-mode', '--out-format', 'ansi', '--fragment', '--style=seashell'])
	p.set_redirect_stdio()
	p.run()

	query := 'SELECT content, type, description FROM snpy_items WHERE snpy_items.uuid IS ?'

	db := sqlite.connect_full(dbpath, [.readonly], 'unix')!
	_ := db.exec_none('PRAGMA synchronous = OFF;PRAGMA cache_size = 5000')

	mut l := unix.listen_stream(socket_path) or { panic(err) }
	defer {
		l.close() or { panic('Error closing the connection!') }
	}

	db := sqlite.connect_full(dbpath, [.readonly], 'unix')!
	outer: for {
		mut new_conn := l.accept() or { continue }
		mut buf := []u8{len: 100, init: 0}
		read := new_conn.read(mut buf) or {
			println('Server read: connection dropped')
			return
		}
		uuid, hl := buf.bytestr().split_once(' ')?
		// println('${uuid} ${hl}')
		row := db.exec_param(query, uuid)!
		snp := row[0].vals

		// TODO: Handle empty description
		// hlighted = $gen->generateString($snp[0]); # highlighted snippet
		// filename := rl.read_line('Enter the file path:')!
		// sw := time.new_stopwatch()
		// if filename == 'exit' {
		// 	return
		// }
		p.stdin_write('eof=\x01;tag=' + endtag + ';syntax=' + synmap[snp[1]] + '\n')

		// p.stdin_write(os.read_file(filename)!)
		p.stdin_write(snp[0] + '\n')
		p.stdin_write('\n\x01\n')

		mut bl := strings.new_builder(512)

		if snp[2] != '' {
			bl.writeln(term.red('DESCRIPTION:') + '\n')
			bl.writeln(snp[2] + '\n')
		}
		bl.writeln(term.red('CODE:') + '\n')

		for {
			result := p.stdout_read()
			bl.write_string(result)
			if result.ends_with(endtag + '\n') {
				// print(bl[0..bl.len - 11].str())
				// println('Greeting the world took: ${sw.elapsed().milliseconds()}ms')
				new_conn.write_string(bl[0..bl.len - 11].str()) or {
					println('Server write: connection dropped')
					return
				}
				new_conn.close()!
				continue outer
			}
		}
	}
}
