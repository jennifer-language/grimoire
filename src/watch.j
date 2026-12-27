# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * The rebuild-on-change loop behind `grimoire serve --watch`.
 *
 * The watching is `fs.watch`: a background poll that diffs a snapshot of the
 * tree and delivers `fs.Event` values, which `fs.next` blocks on. Blocking is
 * what makes this cheap - the loop costs nothing between saves, and the poll it
 * sits on runs outside the interpreter, so the server in the main task is never
 * held up by it.
 *
 * Refreshing the browser is `serve`'s half of the job, not this one: it splices
 * a script into the pages it serves that polls for the build. Nothing here
 * knows about that, and nothing on disk carries it - see `src/serve.j`.
 *
 * The rebuilds run on the main task. The server and the two watchers are tasks
 * that report over one channel: a change to rebuild for, or the server's exit
 * status. A rebuild can load a module plugin, and the interpreter reads a
 * `spawn` that could reach that as one that re-enters the program, which costs
 * every build of the run its read-only parameter borrow (see
 * `@jennifer/plugins/pluginwork.j`).
 * @module watch
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use io;
use fs;
use path;
use os;
use strings;
use time;
use convert;
use channel;

import "./config.j" as config;
import "./build.j" as build;
import "./serve.j" as serve;

# How often `fs.watch` re-scans. Fast enough that a save and a reload feel
# connected, slow enough to stay invisible on a battery.
def const POLL_MS as int init 400;

# How long to wait after the first event of a change before draining the rest.
#
# One scan delivers every path it found changed, and a single save is usually
# several: the file itself, its directory's mtime, an editor's temporary file
# beside it. They are queued together, but this loop can wake on the first one
# while the scan is still pushing the others, and rebuilding once per path would
# make a save cost three builds. Far below the poll interval, so it is invisible;
# far above the gap between two pushes onto a queue.
def const SETTLE_MS as int init 50;

# A message on the channel that starts with this is the server's exit status;
# any other is a change to rebuild for.
def const STOPPED as string init "stopped ";

# absolute is a path as an absolute, cleaned one, so two spellings of the same
# place compare equal: `site`, `./site/` and `/book/site` from `/book`.
func absolute(p as string) as string {
    if (path.isAbs($p)) {
        return path.clean($p);
    }
    return path.clean(path.join(os.cwd(), $p));
}

# ignored is the prefix an event path carries when Grimoire wrote it itself, for
# the book whose output directory sits inside its source tree. That book is why
# this exists: without it the first rebuild writes into the tree being watched,
# which is another change, which is another rebuild, for ever. Draining the queue
# after a build does not fix it - the write lands before the scan that finds it,
# so there is nothing to drain yet.
#
# "" for a watch with nothing of ours underneath it. The prefix is absolute, and
# `ignorable` makes an event path absolute before comparing, so an absolute
# `--out` inside a relative `--src` is recognised as well as a relative one.
func ignored(outDir as string) as string {
    if ($outDir == "") {
        return "";
    }
    return absolute($outDir) + "/";
}

# ignorable reports whether an event is not a source change: a bare directory
# mtime bump, or something Grimoire just wrote.
#
# Directory events are dropped rather than acted on because adding or removing a
# file bumps its directory's mtime, so every child event arrives with one; the
# child is behind it in the queue, and a directory on its own has nothing to
# render.
func ignorable(e as fs.Event, ours as string) {
    if ($e.isDir) {
        return true;
    }
    if ($ours == "") {
        return false;
    }
    return strings.startsWith(absolute($e.path), $ours);
}

# drain empties whatever the same scan already queued, and reports how many of
# those were real changes.
func drain(w as fs.Watcher, ours as string) {
    def changes as int init 0;
    while (fs.hasEvent($w)) {
        def e as fs.Event init fs.next($w);
        if (not ignorable($e, $ours)) {
            $changes = $changes + 1;
        }
    }
    return $changes;
}

# settle waits out the rest of one scan's events and returns how many further
# changes it accounted for.
func settle(w as fs.Watcher, ours as string) {
    time.sleep(time.fromMilliseconds(SETTLE_MS));
    return drain($w, $ours);
}

# rebuild runs one build and reports it, turning a failure into a message rather
# than an exit. A watch loop that died on the first typo in a `SUMMARY.md` would
# be worse than no watch loop at all: the moment a build breaks is the moment the
# loop is most needed.
func rebuild(c as config.Config) {
    try {
        # A rebuild never prunes, whatever the book configured. `serve` already
        # pruned once on the way in, and doing it again on every save would empty
        # the directory the server is answering from - a reader who reloaded at
        # the wrong moment would get a 404 rather than a page - for the sake of
        # deleting a chapter that a rebuild is about to overwrite anyway. The
        # parameter is a value, so this is local to the loop.
        def once as config.Config init $c;
        $once.clean = false;
        def report as build.Report init build.run($once);
        io.printf("rebuilt %d pages into %s/\n", $report.pages, $c.outDir);
        for (def warning in $report.warnings) {
            io.eprintf("grimoire: %s\n", $warning);
        }
    } catch (e) {
        io.eprintf("grimoire: rebuild failed: %s\n", $e.message);
    }
}

# also is the "and 3 more" a multi-file change gets reported with, and "" for
# the single-file save that is the usual case.
func also(count as int) {
    if ($count < 1) {
        return "";
    }
    return " and " + convert.toString($count) + " more";
}

# watchConfig reports changes to the configuration file, and never acts on them.
#
# Saying so is the whole point of watching it apart from the sources. This loop
# holds the configuration resolved when `serve` started, command-line overrides
# included; rebuilding on a changed `grimoire.toml` would quietly use the old
# theme and the old title and look like it had worked.
func watchConfig(configPath as string) {
    def w as fs.Watcher init fs.watch($configPath, fs.WatchOptions{intervalMs: POLL_MS});
    def watching as bool init true;
    while ($watching) {
        try {
            def e as fs.Event init fs.next($w);
            settle($w, "");
            io.printf("%s %s - restart serve to pick it up\n", $e.path, $e.kind);
        } catch (stop) {
            # fs.next errors once the watcher is closed, and that is the way out
            # of a loop that otherwise has none.
            $watching = false;
        }
    }
    return 0;
}

# watchSources reports each change to the source tree on the channel, as the
# line to print, until its watcher is closed.
func watchSources(c as config.Config, events as channel of string) as int {
    def sources as fs.Watcher init fs.watch($c.srcDir, fs.WatchOptions{intervalMs: POLL_MS});
    def ours as string init ignored($c.outDir);
    def watching as bool init true;
    while ($watching) {
        try {
            def e as fs.Event init fs.next($sources);
            if (not ignorable($e, $ours)) {
                def more as int init settle($sources, $ours);
                channel.send($events, $e.path + " " + $e.kind + also($more));
            }
        } catch (stop) {
            # As in watchConfig - a closed watcher releases the loop.
            $watching = false;
        }
    }
    return 0;
}

# serveFor runs the server and reports how it ended on the channel. A server
# that cannot start says why here, where the main task is not listening for a
# throw.
func serveFor(root as string, addr as string, live as bool, events as channel of string) as int {
    def status as int init 1;
    try {
        $status = serve.run($root, $addr, $live);
    } catch (e) {
        io.eprintf("grimoire: %s\n", $e.message);
    }
    channel.send($events, STOPPED + convert.toString($status));
    return $status;
}

/**
 * Serve the output directory, watch the source tree, and rebuild whenever it
 * changes. Runs until the server stops, which on its own it does not.
 * @param c {config.Config} the book configuration
 * @param configPath {string} the configuration file to watch as well ("" for none)
 * @param addr {string} the address to serve on
 * @param live {bool} splice the live-reload script into every page served
 * @return {int} the server's exit status
 */
export func run(c as config.Config, configPath as string, addr as string, live as bool) as int {
    def events as channel of string init channel.make(64);
    def root as string init $c.outDir;
    spawn {
        return serveFor($root, $addr, $live, $events);
    };
    spawn {
        return watchSources($c, $events);
    };
    if ($configPath != "" and fs.isFile($configPath)) {
        spawn {
            return watchConfig($configPath);
        };
    }
    while (true) {
        def message as string init channel.recv($events);
        if (strings.startsWith($message, STOPPED)) {
            return convert.toInt($message[len(STOPPED)..len($message)]);
        }
        io.printf("%s - rebuilding\n", $message);
        rebuild($c);
    }
    return 0;
}

/**
 * The one-line notice `serve` prints when watching, which says whether the
 * browser will follow along on its own or has to be told.
 * @param c {config.Config} the book configuration
 * @param live {bool} whether the pages served carry the reload script
 * @return {string} the notice
 */
export func notice(c as config.Config, live as bool) as string {
    if ($live) {
        return "watching " + $c.srcDir + "/ for changes (the page reloads itself)";
    }
    return "watching " + $c.srcDir + "/ for changes (reload the page to see them)";
}
