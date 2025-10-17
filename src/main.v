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


fn main() {

	// if !os.is_dir(fpid) {
	// 	os.mkdir_all(os.dir(fpid)) or { panic('Could not create pid file directory!') }
	// }

	if os.is_file(fpid) {
		pid := os.read_file(fpid) or { panic('Could not read PID file!') }
		if pid != '' && os.is_dir('/proc/${pid}') {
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

	os.chdir('/')!

	// Run highlight in service-mode
	mut p := os.new_process(hl_bin)
	p.set_args(['--service-mode', '--out-format=ansi', '--fragment', '--style=seashell'])
	p.set_redirect_stdio()
	p.run()

	// Register signal handlers
	// signal_handler := fn (signal os.Signal) { match signal {
	signal_handler := fn [mut p] (signal os.Signal) { match signal {
			.term, .int {
			  // p will be killed by the os anyway.
				p.signal_term()
				os.rm(fpid) or { panic('Could not delete PID file') }
			  exit(0)
			}
			else {
				println('Received unknown signal: ${signal}')
			}
		}
	}
	os.signal_opt(.term, signal_handler)!
	os.signal_opt(.int, signal_handler)!

	query := 'SELECT
	content,
	type,
	description,
	title
	FROM snpy_items
	WHERE snpy_items.uuid IS ?'

	db := sqlite.connect_full(dbpath, [.readonly], 'unix')!
	_ := db.exec_none('PRAGMA synchronous = OFF;PRAGMA cache_size = 5000')

	mut l := unix.listen_stream(socket_path) or { panic(err) }
	defer {
		l.close() or { panic('Error closing the connection!') }
	}

	mut cacher := cache.new(cleanup_interval: time.second * 3600)
	mut cached := cacher.table('snippets')!
	outer: for {
		mut new_conn := l.accept() or { continue }
		mut buf := []u8{len: 100, init: 0}
		read := new_conn.read(mut buf) or {
			println('Server read: connection dropped')
			return
		}

		// uuid, hl := buf[..read].bytestr().split_once(' ') or { 'ccache', '' }
		input := buf[..read].bytestr()

		if input.starts_with('ccache') {
			_, uuid := input.split_once(' ') or { '', '' }
			if uuid == '' {
				cached.flush()
			} else {
				cached.delete(uuid) or { panic('Cached item could not be deleted!') }
			}
			new_conn.write_string('cleared')!
			new_conn.close()!
			continue outer
		}

		// For now, the only other possible request is dumping
		in_arr := input.split(' ')
		uuid := in_arr[0]
		hl := in_arr[1]
		if !cached.exists(uuid) {
			row := db.exec_param(query, uuid)!
			snp := row[0].vals

			syn := if snp[1] in synmap { synmap[snp[1]] } else { snp[1] }

			// Send snippet content to the highlight process
			p.stdin_write('eof=\x01;tag=${endtag};syntax=${syn}\n')
			p.stdin_write(snp[0] + '\n')
			p.stdin_write('\n\x01\n')

			// The output buffer to be returned as the snippet preview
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
