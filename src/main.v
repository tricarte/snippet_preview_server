module main

import os
import strings
import time
import db.sqlite
import net.unix
import term
import xiusin.cache

#include <unistd.h>

fn C.setsid() int

const endtag = '<endtag/>'
const socket_path = '/tmp/preview_server.sock'
const dbpath = os.home_dir() + '/repos/sniploc-bulma-carton/src/db/dbase.sqlite'
// const fpid = os.home_dir() + '/.local/state/snippet_preview_server/pid'
const fpid = os.temp_dir() + '/sps.pid'

const hl_bin = os.find_abs_path_of_executable('highlight') or {
	eprintln('highlight is not installed or permission error!')
	exit(1)
}

struct CacheItem {
	hl      string
	nohl    string
	snptype string
}

const synmap = {
	'python':          'py'
	'plaintext':       'txt'
	'sh':              'shellscript'
	'vim':             'vimscript'
	'inode/directory': 'txt'
}

fn signal_handler(signal os.Signal) {
	match signal {
		.term, .int {
			os.rm(fpid) or { panic('Could not delete PID file') }
		}
		else {
			println('Received unknown signal: ${signal}')
		}
	}
}

fn main() {
	// Register signal handlers
	os.signal_opt(.term, signal_handler)!
	os.signal_opt(.int, signal_handler)!

	// if !os.is_dir(fpid) {
	// 	os.mkdir_all(os.dir(fpid)) or { panic('Could not create pid file directory!') }
	// }

	if os.is_file(fpid) {
		pid := os.read_file(fpid) or { panic('Could not read PID file!') }
		if os.is_dir('/proc/${pid}') {
			println('Process is already running!')
			exit(0)
		} else {
			os.rm(fpid) or { panic('Could not delete PID file') }
		}
	}

	mut pid := os.fork()
	if pid < 0 {
		panic('Fork failed')
	}
	if pid > 0 {
		// Parent process exits
		exit(0)
	}

	if C.setsid() < 0 {
		panic('Could not detach')
	}

	pid = os.fork()
	if pid < 0 {
		panic('Fork failed')
	}
	if pid > 0 {
		// Parent process exits
		exit(0)
	}

	// We continue our way as a fork.

	println('Service PID: ${os.getpid()}')
	mut fp := os.create(fpid) or { panic('PID file could not be created!') }
	fp.write_string(os.getpid().str()) or { panic('PID file could not be written!') }
	fp.close()

	// defer {
	// 	// TODO: reboot and shutdown, this file does not get cleaned!
	// 	os.rm(fpid) or { panic('Could not remove PID file!') }
	// }

	os.chdir('/')!

	// Redirect standard file descriptors to /dev/null
	// If you don't do this then the terminal will hang
	// when you want to close it.
	mut stdin := os.stdin()
	mut stdout := os.stdout()
	mut stderr := os.stderr()
	stdin.reopen('/dev/null', 'r')!
	stdout.reopen('/dev/null', 'w')!
	stderr.reopen('/dev/null', 'w')!

	// Run highlight in service-mode
	mut p := os.new_process(hl_bin)
	p.set_args(['--service-mode', '--out-format=ansi', '--fragment', '--style=seashell'])
	p.set_redirect_stdio()
	p.run()

	query := 'SELECT content, type, description, title FROM snpy_items WHERE snpy_items.uuid IS ?'

	db := sqlite.connect_full(dbpath, [.readonly], 'unix')!
	_ := db.exec_none('PRAGMA synchronous = OFF;PRAGMA cache_size = 5000')

	mut l := unix.listen_stream(socket_path) or { panic(err) }
	defer {
		l.close() or { panic('Error closing the connection!') }
	}

	mut cacher := cache.new(cleanup_interval: time.second * 3600)
	mut cached := cacher.table('snippets')!
	outer: for {
		// TODO: continue thing
		mut new_conn := l.accept() or { continue }
		mut buf := []u8{len: 100, init: 0}
		read := new_conn.read(mut buf) or {
			println('Server read: connection dropped')
			return
		}

		// NOTICE: This code has to change if you will handle more arguments.
		// If there are two arguments, then we query for a snippet
		// If only one argument, then we want to clear the cache
		// TODO: Handle the input by checking words
		uuid, hl := buf[..read].bytestr().split_once(' ') or { 'ccache', '' }

		if uuid == 'ccache' {
			cached.flush()
			new_conn.write_string('cleared')!
			new_conn.close()!
			continue outer
		}

		if !cached.exists(uuid) {
			row := db.exec_param(query, uuid)!
			snp := row[0].vals

			syn := if snp[1] in synmap { synmap[snp[1]] } else { snp[1] }

			p.stdin_write('eof=\x01;tag=${endtag};syntax=${syn}\n')

			p.stdin_write(snp[0] + '\n')
			p.stdin_write('\n\x01\n')

			mut bl := strings.new_builder(512)

			// The title
			bl.writeln(term.bold(term.underline(term.green(snp[3]))) + '\n')

			if snp[2] != '' {
				bl.writeln(term.red('DESCRIPTION:') + '\n')
				bl.writeln(snp[2] + '\n')
			}
			bl.writeln(term.red('CODE:') + '\n')

			// Read highlighted code from 'highlight'
			for {
				result := p.stdout_read()
				bl.write_string(result)
				// TODO: This 'if' is really necessary?
				if result.ends_with(endtag + '\n') {
					new_conn.write_string(bl[..bl.len - 11].str()) or {
						println('Server write: connection dropped')
						return
					}

					cached.not_found_add(uuid, CacheItem{
						hl:      bl[..bl.len - 11].str()
						nohl:    snp[0]
						snptype: snp[1]
					}, 0)
					new_conn.close()!
					continue outer
				}
			} // end of inner for
		} else { // Cache does not exist!
			if hl == 'hl' {
				new_conn.write_string(cached.value(uuid)!.json[CacheItem]()!.hl)!
			} else {
				new_conn.write_string(cached.value(uuid)!.json[CacheItem]()!.nohl)!
			}
			new_conn.close()!
		} // end of cache check
	} // end of outer for
}
