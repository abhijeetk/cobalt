
    (async function() {
        // ---------------------------------------------------------------
        // Settings
        // ---------------------------------------------------------------
        var SEEKED_TIMEOUT_MS = 10000;  // Same as hls-seek-ticket-test.html.
        var SETTLE_MS = 1500;           // Between seeks of one series.
        var OBSERVE_MS = 3000;          // Keep logging events after the verdict.
        var GAP_MS = 20;                // rapid: time between the seeks.
        var HAVE_FUTURE_DATA = 3;
        var PUMP_AHEAD_S = 30;          // outbuf/manual: keep this much ahead.
        var PUMP_BEHIND_S = 10;         // and this much behind the playhead.
        var KEEP_BEHIND_S = 90;         // manual: remove data older than this.
        var OUTBUF_TARGETS = [[150, 90], [210, 65], [120, 45]];  // outbuf, per run.

        var video = document.getElementById('video');
        var logEl = document.getElementById('log');
        var overlayEl = document.getElementById('overlay');

        // Cobalt has no URLSearchParams in every version, so parse by hand.
        function getParam(name) {
            var query = window.location.search.replace(/^\?/, '').split('&');
            for (var i = 0; i < query.length; i++) {
                var kv = query[i].split('=');
                if (decodeURIComponent(kv[0]) === name) {
                    return kv.length > 1 ? decodeURIComponent(kv[1]) : '';
                }
            }
            return null;
        }

        var caseName = getParam('case') || 'inbuf';
        var runs = parseInt(getParam('runs') || '1', 10) || 1;
        var mediaBase = getParam('media') || 'mse/media/';

        // ---------------------------------------------------------------
        // Logging
        // ---------------------------------------------------------------
        var MAX_LOG_LINES = 300;
        var logLines = [];
        function log(msg) {
            var line = '[' + (performance.now() / 1000).toFixed(3) + 's] ' + msg;
            logLines.push(line);
            if (logLines.length > MAX_LOG_LINES) logLines.shift();
            logEl.textContent = logLines.join('\n');
            console.log('[MseSeekTest] ' + msg);
        }

        function wait(ms) {
            return new Promise(function(r) { setTimeout(r, ms); });
        }

        function rangesText(r) {
            var parts = [];
            for (var i = 0; i < r.length; i++) {
                parts.push('[' + r.start(i).toFixed(2) + ',' + r.end(i).toFixed(2) + ']');
            }
            return parts.join('') || '[]';
        }

        function state() {
            return 'currentTime=' + video.currentTime.toFixed(3) +
                ' readyState=' + video.readyState +
                ' seeking=' + video.seeking +
                ' ended=' + video.ended +
                ' paused=' + video.paused;
        }

        function inRanges(r, t) {
            for (var i = 0; i < r.length; i++) {
                if (t >= r.start(i) && t < r.end(i)) return true;
            }
            return false;
        }

        // ---------------------------------------------------------------
        // Media element events, with readyState. TL times are ms since t0
        // (the first seek of the case; page start for manual).
        // ---------------------------------------------------------------
        var t0 = performance.now();
        var recording = false;
        var events = [];
        var seeks = [];        // One entry per JS seek.
        var currentSeek = null;

        function nowMs() { return Math.round(performance.now() - t0); }

        ['loadstart', 'loadedmetadata', 'loadeddata', 'durationchange',
         'seeking', 'seeked', 'ended', 'play', 'pause', 'playing', 'waiting',
         'stalled', 'canplay', 'canplaythrough', 'emptied', 'error'].forEach(function(ev) {
            video.addEventListener(ev, function() {
                if (!recording) {
                    log('event ' + ev + ' (before the test) ' + state());
                    return;
                }
                var ms = nowMs();
                var e = { name: ev, ms: ms, rs: video.readyState, ct: video.currentTime,
                          seek: currentSeek ? currentSeek.n : -1 };
                events.push(e);
                log('  TL +' + ms + 'ms event ' + ev + '  ' + state());
                onSeekEvent(e);
            });
        });

        // Per-seek bookkeeping. A seeked belongs to the latest JS seek.
        function onSeekEvent(e) {
            var s = currentSeek;
            if (!s) return;
            if (e.name === 'waiting') {
                if (s.seekedMs < 0) s.waiting++; else if (e.ms - s.seekedMs < 1000) s.waitingAfter++;
            }
            if (e.name === 'seeked' && s.seekedMs < 0) {
                s.seekedMs = e.ms;
                s.rs = e.rs;
                s.ct = e.ct;
                s.latency = e.ms - s.startMs;
                if (e.rs < HAVE_FUTURE_DATA) s.early = true;
                log('  SEEK n=' + s.n + ' done target=' + s.target.toFixed(3) +
                    ' latencyMs=' + s.latency + ' rsAtSeeked=' + s.rs +
                    ' waiting=' + s.waiting + (s.early ? ' EARLY_SEEKED' : ''));
                // In a rapid series one seeked ends every superseded seek too.
                seeks.forEach(function(o) {
                    if (o !== s && o.seekedMs < 0 && !o.superseded) o.superseded = true;
                });
            }
            if (e.name === 'ended' && s.endedMs < 0) s.endedMs = e.ms;
        }

        function seekTo(t, label) {
            var s = { n: seeks.length + 1, target: t, from: video.currentTime,
                      startMs: nowMs(), seekedMs: -1, endedMs: -1, rs: -1, ct: -1,
                      latency: -1, waiting: 0, waitingAfter: 0, early: false,
                      superseded: false, inbuf: inRanges(video.buffered, t), label: label || '' };
            seeks.push(s);
            currentSeek = s;
            log('  TL +' + s.startMs + 'ms JS sets currentTime = ' + t.toFixed(3) +
                ' (seek n=' + s.n + (label ? ' ' + label : '') + ' from=' + s.from.toFixed(3) +
                ' inbuf=' + s.inbuf + ' buffered=' + rangesText(video.buffered) + ')');
            video.currentTime = t;
            return s;
        }

        // Resolves when |done()| is true or the timeout passes.
        async function waitUntil(done, timeoutMs) {
            var start = performance.now();
            while (performance.now() - start < timeoutMs) {
                if (done()) return true;
                await wait(20);
            }
            return done();
        }

        async function waitSeeked(s) {
            return waitUntil(function() { return s.seekedMs >= 0 && !video.seeking; },
                             SEEKED_TIMEOUT_MS);
        }

        // ---------------------------------------------------------------
        // MediaSource setup and segment appends
        // ---------------------------------------------------------------
        log('case=' + caseName + ' runs=' + runs + ' media=' + mediaBase +
            ' ua=' + navigator.userAgent);
        var manifest = await (await fetch(mediaBase + 'manifest.json')).json();
        log('manifest duration=' + manifest.duration + ' segments=' + manifest.segments.length +
            ' videoMime=' + manifest.videoMime + ' audioMime=' + manifest.audioMime);

        [manifest.videoMime, manifest.audioMime,
         'video/mp4; codecs="avc1.4d401e"', 'video/webm; codecs="vp9"',
         'audio/webm; codecs="opus"', 'video/mp2t; codecs="avc1.64001f,mp4a.40.2"',
         'application/x-mpegURL'].forEach(function(m) {
            log('isTypeSupported(' + m + ')=' + MediaSource.isTypeSupported(m) +
                ' canPlayType=' + JSON.stringify(video.canPlayType(m)));
        });

        var ms = new MediaSource();
        var sbVideo = null;
        var sbAudio = null;
        ms.addEventListener('sourceopen', function() { log('mediasource sourceopen'); });
        ms.addEventListener('sourceended', function() { log('mediasource sourceended'); });
        ms.addEventListener('sourceclose', function() { log('mediasource sourceclose'); });
        video.src = URL.createObjectURL(ms);
        log('video.src=' + video.src);
        if (ms.readyState !== 'open') {
            await new Promise(function(r) {
                ms.addEventListener('sourceopen', r, { once: true });
            });
        }

        sbVideo = ms.addSourceBuffer(manifest.videoMime);
        sbAudio = ms.addSourceBuffer(manifest.audioMime);
        ms.duration = manifest.duration;
        log('addSourceBuffer done, duration=' + ms.duration);

        function appendTo(sb, data) {
            return new Promise(function(resolve, reject) {
                function done() {
                    sb.removeEventListener('updateend', done);
                    sb.removeEventListener('error', fail);
                    resolve();
                }
                function fail(e) {
                    sb.removeEventListener('updateend', done);
                    sb.removeEventListener('error', fail);
                    reject(new Error('SourceBuffer error'));
                }
                sb.addEventListener('updateend', done);
                sb.addEventListener('error', fail);
                sb.appendBuffer(data);
            });
        }

        function removeFrom(sb, start, end) {
            return new Promise(function(resolve) {
                sb.addEventListener('updateend', resolve, { once: true });
                sb.remove(start, end);
            });
        }

        // All SourceBuffer work runs one at a time on this chain.
        var queue = Promise.resolve();
        function enqueue(fn) {
            queue = queue.then(fn).catch(function(e) { log('append ERROR ' + e); });
            return queue;
        }

        async function fetchBytes(url) {
            var r = await fetch(mediaBase + url);
            if (!r.ok) throw new Error('fetch ' + url + ' status ' + r.status);
            return r.arrayBuffer();
        }

        // Init segments first.
        await enqueue(async function() {
            var vi = await fetchBytes('video/init.mp4');
            var ai = await fetchBytes('audio/init.mp4');
            await appendTo(sbVideo, vi);
            await appendTo(sbAudio, ai);
            log('append init v=' + vi.byteLength + 'B a=' + ai.byteLength + 'B');
        });

        function segBuffered(seg) {
            var a = seg.start + 0.1;
            var b = seg.end - 0.1;
            return inRanges(sbVideo.buffered, a) && inRanges(sbVideo.buffered, b) &&
                inRanges(sbAudio.buffered, a) && inRanges(sbAudio.buffered, b);
        }

        var inFlight = {};
        function appendSegment(i, why) {
            if (inFlight[i]) return inFlight[i];
            var seg = manifest.segments[i];
            inFlight[i] = enqueue(async function() {
                if (segBuffered(seg)) return;
                var t = performance.now();
                var v = await fetchBytes(seg.video);
                var a = await fetchBytes(seg.audio);
                if (ms.readyState === 'ended') log('append reopens the MediaSource');
                await appendTo(sbVideo, v);
                await appendTo(sbAudio, a);
                log('append seg=' + i + ' [' + seg.start + ',' + seg.end + '] why=' + (why || '') +
                    ' v=' + v.byteLength + 'B a=' + a.byteLength + 'B took=' +
                    Math.round(performance.now() - t) + 'ms buffered=' +
                    rangesText(video.buffered) + ' v' + rangesText(sbVideo.buffered) +
                    ' a' + rangesText(sbAudio.buffered));
            }).then(function() { delete inFlight[i]; });
            return inFlight[i];
        }

        function segmentsFor(from, to) {
            var list = [];
            manifest.segments.forEach(function(seg) {
                if (seg.end > from && seg.start < to) list.push(seg.index);
            });
            return list;
        }

        async function appendRange(from, to, why) {
            var list = segmentsFor(from, to);
            for (var i = 0; i < list.length; i++) await appendSegment(list[i], why);
        }

        // Keeps segments around the playhead (outbuf, manual).
        var pumpOn = false;
        var endOfStreamCalled = false;
        async function pump(why) {
            var t = video.currentTime;
            await appendRange(Math.max(0, t - PUMP_BEHIND_S), t + PUMP_AHEAD_S, why);
            var last = manifest.segments[manifest.segments.length - 1];
            if (segBuffered(last) && ms.readyState === 'open' && !sbVideo.updating &&
                !sbAudio.updating && t > last.start - PUMP_AHEAD_S) {
                log('endOfStream() (pump) buffered=' + rangesText(video.buffered));
                ms.endOfStream();
                endOfStreamCalled = true;
            }
        }
        async function trimBehind() {
            var cut = video.currentTime - KEEP_BEHIND_S;
            if (cut <= 0 || video.buffered.length === 0 || video.buffered.start(0) >= cut) return;
            await enqueue(async function() {
                await removeFrom(sbVideo, 0, cut);
                await removeFrom(sbAudio, 0, cut);
                log('remove [0,' + cut.toFixed(2) + '] buffered=' + rangesText(video.buffered));
            });
        }
        setInterval(function() {
            if (!pumpOn || video.seeking) return;
            pump('playhead');
            if (caseName === 'manual') trimBehind();
        }, 1000);
        video.addEventListener('seeking', function() {
            if (pumpOn) pump('seeking');
        });

        // Status line (and the manual overlay).
        setInterval(function() {
            document.getElementById('status').textContent =
                caseName + ' | ' + state() + ' | buffered=' + rangesText(video.buffered);
            if (caseName === 'manual') drawOverlay();
        }, 100);

        async function startPlayback(minTime) {
            var p = video.play();
            if (p && p.catch) p.catch(function(e) { log('play() rejected: ' + e); });
            var ok = await waitUntil(function() {
                return !video.paused && video.readyState >= HAVE_FUTURE_DATA &&
                    video.currentTime >= minTime;
            }, 20000);
            log('playback started ok=' + ok + ' ' + state() +
                ' buffered=' + rangesText(video.buffered));
            return ok;
        }

        function finish(result, why, extra) {
            log('RESULT case=' + caseName + ' ' + result + (why ? ' (' + why + ')' : '') +
                ' ' + extra + ' final{' + state() + '}');
            var resultEl = document.getElementById('result');
            resultEl.textContent = result + (why ? ' (' + why + ')' : '');
            resultEl.className = result === 'PASS' ? 'ok' : 'error';
            log('Summary: ' + result + ' case=' + caseName);
        }

        function seekFields(list) {
            return 'seeks=' + list.map(function(s) {
                return 'n' + s.n + '{t=' + s.target.toFixed(2) + ',inbuf=' + s.inbuf +
                    ',ms=' + s.latency + ',rs=' + s.rs + ',waiting=' + s.waiting +
                    ',waitingAfter=' + s.waitingAfter +
                    (s.superseded ? ',superseded' : '') + (s.early ? ',EARLY' : '') + '}';
            }).join(';');
        }

        // ---------------------------------------------------------------
        // Manual mode (Apple TV remote)
        // ---------------------------------------------------------------
        // Key codes Cobalt sends for the Siri Remote on tvOS
        // (content/browser/renderer_host/render_widget_host_view_tvos_uiview.mm):
        // Left 37, Up 38, Right 39, Down 40, Select = Enter 13,
        // Play/Pause = MediaPlayPause 179, Menu = Escape 27 (also goes to the system).
        // Arrows auto-repeat while held; repeats are logged and ignored.
        var KEY_SEEK = { 37: -5, 39: 5, 38: 30, 40: -30 };
        var KEY_TOGGLE = { 13: true, 179: true };

        function lastSeekText() {
            var s = seeks.length ? seeks[seeks.length - 1] : null;
            if (!s) return 'last seek: none';
            return 'last seek n=' + s.n + ' ' + s.from.toFixed(1) + ' -> ' + s.target.toFixed(1) +
                '  latency=' + (s.latency >= 0 ? s.latency + 'ms' : 'pending') +
                '  rs@seeked=' + s.rs + '  waiting=' + s.waiting + (s.early ? '  EARLY' : '');
        }

        function drawOverlay() {
            var early = seeks.filter(function(s) { return s.early; }).length;
            overlayEl.textContent =
                'MSE manual   t=' + video.currentTime.toFixed(2) + ' / ' +
                (isFinite(video.duration) ? video.duration.toFixed(1) : '?') + '\n' +
                'readyState=' + video.readyState + '  seeking=' + video.seeking +
                '  paused=' + video.paused + '  ended=' + video.ended + '\n' +
                'buffered=' + rangesText(video.buffered) + '\n' +
                lastSeekText() + '\n' +
                'seeks=' + seeks.length + '  early seeked=' + early + '\n' +
                '<- -5s   -> +5s   up +30s   down -30s   select play/pause';
        }

        async function runManual() {
            overlayEl.style.display = 'block';
            recording = true;
            t0 = performance.now();
            pumpOn = true;
            await pump('start');
            document.addEventListener('keydown', function(e) {
                log('keydown key=' + e.key + ' keyCode=' + e.keyCode + ' code=' + e.code +
                    ' repeat=' + e.repeat + ' ' + state());
                if (e.keyCode in KEY_SEEK) {
                    e.preventDefault();
                    if (e.repeat) { log('  repeat ignored'); return; }
                    var d = video.duration;
                    var t = Math.max(0, Math.min(video.currentTime + KEY_SEEK[e.keyCode],
                                                 (isFinite(d) ? d : manifest.duration) - 0.1));
                    seekTo(t, 'key=' + e.key);
                } else if (e.keyCode in KEY_TOGGLE) {
                    e.preventDefault();
                    if (e.repeat) return;
                    if (video.paused) {
                        log('  play() from key');
                        var p = video.play();
                        if (p && p.catch) p.catch(function(err) { log('play() rejected: ' + err); });
                    } else {
                        log('  pause() from key');
                        video.pause();
                    }
                }
            });
            document.addEventListener('keyup', function(e) {
                log('keyup key=' + e.key + ' keyCode=' + e.keyCode);
            });
            await startPlayback(0);
            log('manual mode ready');
        }

        // ---------------------------------------------------------------
        // Automated cases
        // ---------------------------------------------------------------
        // Seeks one at a time, waiting for seeked and SETTLE_MS in between.
        async function seekSeries(deltas, label) {
            var list = [];
            for (var i = 0; i < deltas.length; i++) {
                var t = video.currentTime + deltas[i];
                var s = seekTo(t, label + ' delta=' + deltas[i]);
                list.push(s);
                var ok = await waitSeeked(s);
                if (!ok) { log('  seek n=' + s.n + ' TIMEOUT ' + state()); break; }
                await wait(SETTLE_MS);
            }
            return list;
        }

        function checkSeeked(list) {
            for (var i = 0; i < list.length; i++) {
                var s = list[i];
                if (s.superseded) continue;
                if (s.seekedMs < 0) return 'no seeked for seek n=' + s.n;
                if (s.rs < HAVE_FUTURE_DATA) return 'seeked at readyState ' + s.rs + ' (seek n=' + s.n + ')';
            }
            return '';
        }

        async function runCase() {
            var list = [];
            var why = '';
            if (caseName === 'inbuf' || caseName === 'rapid' || caseName === 'paused') {
                await appendRange(0, 60, 'initial');
                if (!await startPlayback(6)) return finish('FAIL', 'playback did not start', '');
                await waitUntil(function() {
                    return video.buffered.length && video.buffered.end(0) >= 50;
                }, 10000);
                log('well buffered: ' + state() + ' buffered=' + rangesText(video.buffered));
                t0 = performance.now();
                recording = true;
                for (var r = 1; r <= runs; r++) {
                    log('run ' + r + '/' + runs);
                    if (caseName === 'inbuf') {
                        list = list.concat(await seekSeries([2, -3, 5, 2, -3], 'inbuf'));
                    } else if (caseName === 'paused') {
                        video.pause();
                        await wait(1000);
                        log('paused before the seeks: ' + state());
                        list = list.concat(await seekSeries([3, -4], 'paused'));
                        video.play();
                        await wait(SETTLE_MS);
                    } else {
                        var base = video.currentTime;
                        var deltas = [2, -3, 5, 1, 4];
                        var burst = [];
                        for (var k = 0; k < deltas.length; k++) {
                            burst.push(seekTo(base + deltas[k], 'rapid ' + (k + 1) + '/' + deltas.length));
                            if (k + 1 < deltas.length) await wait(GAP_MS);
                        }
                        var lastS = burst[burst.length - 1];
                        await waitSeeked(lastS);
                        await wait(SETTLE_MS);
                        if (Math.abs(video.currentTime - lastS.target) > 3) {
                            why = why || 'ended away from the last target, t=' + video.currentTime.toFixed(2);
                        }
                        list = list.concat(burst);
                    }
                }
            } else if (caseName === 'outbuf') {
                await appendRange(0, 40, 'initial');
                pumpOn = false;  // Appends only on seeking, until the seeks are done.
                if (!await startPlayback(5)) return finish('FAIL', 'playback did not start', '');
                t0 = performance.now();
                recording = true;
                var outHandler = function() {
                    log('  seeking handler: append around ' + video.currentTime.toFixed(2));
                    appendRange(video.currentTime, video.currentTime + 20, 'seeking');
                };
                video.addEventListener('seeking', outHandler);
                for (var r2 = 1; r2 <= runs; r2++) {
                    log('run ' + r2 + '/' + runs);
                    // Pairs that are never buffered by an earlier run.
                    var targets = OUTBUF_TARGETS[(r2 - 1) % OUTBUF_TARGETS.length];
                    for (var j = 0; j < targets.length; j++) {
                        var s = seekTo(targets[j], 'outbuf');
                        list.push(s);
                        if (!await waitSeeked(s)) { log('  TIMEOUT ' + state()); break; }
                        if (Math.abs(s.ct - s.target) > 1) why = why || 'seeked at t=' + s.ct.toFixed(2);
                        await wait(SETTLE_MS);
                    }
                }
                video.removeEventListener('seeking', outHandler);
                list.forEach(function(s) {
                    if (s.inbuf) why = why || 'target ' + s.target + ' was already buffered';
                });
            } else if (caseName === 'end') {
                await appendRange(0, 20, 'initial');
                await appendRange(manifest.duration - 20, manifest.duration, 'tail');
                await enqueue(async function() {
                    log('endOfStream() buffered=' + rangesText(video.buffered));
                    ms.endOfStream();
                });
                log('after endOfStream: duration=' + video.duration + ' ms.readyState=' + ms.readyState);
                if (!await startPlayback(3)) return finish('FAIL', 'playback did not start', '');
                t0 = performance.now();
                recording = true;
                for (var r3 = 1; r3 <= runs; r3++) {
                    log('run ' + r3 + '/' + runs);
                    var d = video.duration;
                    var endTargets = [d - 0.5, d];
                    for (var j2 = 0; j2 < endTargets.length; j2++) {
                        // No play() here: play() after `ended` restarts from 0.
                        var se = seekTo(endTargets[j2], 'end');
                        list.push(se);
                        var left = await waitUntil(function() {
                            return !video.seeking && (se.seekedMs >= 0 || se.endedMs >= 0);
                        }, SEEKED_TIMEOUT_MS);
                        se.left = left;
                        if (!left) { why = why || 'still seeking after ' + SEEKED_TIMEOUT_MS + 'ms (seek n=' + se.n + ')'; break; }
                        await wait(SETTLE_MS);
                    }
                }
                await wait(OBSERVE_MS);
                recording = false;
                return finish(why ? 'FAIL' : 'PASS', why,
                    'duration=' + video.duration.toFixed(3) + ' earlySeeked=' +
                    list.filter(function(s) { return s.early; }).length + ' ' + seekFields(list));
            } else if (caseName === 'endedseek') {
                await appendRange(0, 20, 'initial');
                await appendRange(manifest.duration - 20, manifest.duration, 'tail');
                await enqueue(async function() {
                    log('endOfStream() buffered=' + rangesText(video.buffered));
                    ms.endOfStream();
                });
                log('after endOfStream: duration=' + video.duration + ' ms.readyState=' + ms.readyState);
                if (!await startPlayback(3)) return finish('FAIL', 'playback did not start', '');
                t0 = performance.now();
                recording = true;
                var endedCount = function() {
                    return events.filter(function(e) { return e.name === 'ended'; }).length;
                }
                var snap = function(tag) {
                    var v = 'ended=' + video.ended + ' paused=' + video.paused +
                        ' seeking=' + video.seeking + ' rs=' + video.readyState +
                        ' ct=' + video.currentTime.toFixed(6) + ' dur=' + video.duration.toFixed(6) +
                        ' endedEvents=' + endedCount();
                    log('  ENDEDSEEK ' + tag + ' ' + v);
                    return v;
                }
                var notes = [];
                for (var r4 = 1; r4 <= runs; r4++) {
                    log('run ' + r4 + '/' + runs);
                    var dd = video.duration;
                    // Step 0: reach `ended` by playing out the last 0.5 s.
                    var n0 = endedCount();
                    var s0 = seekTo(dd - 0.5, 'to-end-play');
                    list.push(s0);
                    if (video.paused) { var p0 = video.play(); if (p0 && p0.catch) p0.catch(function(err) { log('play() rejected: ' + err); }); }
                    var gotEnded = await waitUntil(function() { return endedCount() > n0; }, SEEKED_TIMEOUT_MS);
                    snap('step0 after play-out gotEnded=' + gotEnded);
                    if (!gotEnded) { why = why || 'run ' + r4 + ': playback did not reach ended'; break; }
                    await wait(SETTLE_MS);
                    // Step A: seek to duration while ended and paused.
                    var nA = endedCount();
                    var sA = seekTo(dd, 'A-seek-to-duration');
                    list.push(sA);
                    var leftA = await waitUntil(function() {
                        return !video.seeking && (sA.seekedMs >= 0 || sA.endedMs >= 0);
                    }, SEEKED_TIMEOUT_MS);
                    await wait(2000);
                    var vA = snap('stepA leftSeeking=' + leftA + ' newEndedEvents=' + (endedCount() - nA));
                    if (!leftA) why = why || 'run ' + r4 + ' A: still seeking';
                    else if (!video.ended) why = why || 'run ' + r4 + ' A: video.ended false after seek to duration (' + vA + ')';
                    notes.push('A' + r4 + '[ended=' + video.ended + ',evt=' + (endedCount() - nA) + ',ct=' + video.currentTime.toFixed(3) + ']');
                    // Step B: seek just before the end, play, expect `ended` again.
                    var nB = endedCount();
                    var sB = seekTo(dd - 0.2, 'B-seek-then-play');
                    list.push(sB);
                    await waitSeeked(sB);
                    var pB = video.play(); if (pB && pB.catch) pB.catch(function(err) { log('play() rejected: ' + err); });
                    var gotB = await waitUntil(function() { return endedCount() > nB; }, SEEKED_TIMEOUT_MS);
                    snap('stepB gotEnded=' + gotB);
                    if (!gotB) why = why || 'run ' + r4 + ' B: no ended after seek to duration - 0.2 and play()';
                    notes.push('B' + r4 + '[evt=' + gotB + ']');
                    await wait(SETTLE_MS);
                }
                await wait(OBSERVE_MS);
                recording = false;
                return finish(why ? 'FAIL' : 'PASS', why,
                    'duration=' + video.duration.toFixed(3) + ' ' + notes.join(' ') + ' ' + seekFields(list));
            } else {
                return finish('FAIL', 'unknown case', '');
            }

            await wait(OBSERVE_MS);
            recording = false;
            why = checkSeeked(list) || why;
            var early = list.filter(function(s) { return s.early; }).length;
            var lat = list.filter(function(s) { return s.latency >= 0; })
                .map(function(s) { return s.latency; });
            finish(why ? 'FAIL' : 'PASS', why,
                'runs=' + runs + ' seekCount=' + list.length + ' earlySeeked=' + early +
                ' seekedCount=' + events.filter(function(e) { return e.name === 'seeked'; }).length +
                ' latencyMs=' + lat.join(',') + ' ' + seekFields(list));
        }

        try {
            if (caseName === 'manual') await runManual(); else await runCase();
        } catch (e) {
            log('RESULT case=' + caseName + ' FAIL (exception ' + e + ')');
            log('Summary: FAIL case=' + caseName);
        }
    })();
    