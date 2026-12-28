import Foundation

@main
enum ChromeVideoTests {
    static func main() async throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try await makeMovie(folder.appendingPathComponent("silent.mp4"))

        // The standalone HTML is compiled before Chrome starts. Give each production
        // expression a local clock starting at generation time so the 300 ms expiry
        // still runs during evaluation, without changing the page or system clock.
        func expression(_ source: String) -> String {
            let epoch = Int(Date.now.timeIntervalSince1970 * 1000)
            return "() => { const start=performance.now(), Date={now:()=>\(epoch)+performance.now()-start}; return \(source); }"
        }

        let token = UUID()
        let read = expression(WebVideo.readScript(token: token))
        let bundle = "com.google.Chrome", pid = ProcessInfo.processInfo.processIdentifier
        let state = WebVideo.parse("\(token.uuidString),0,120", bundle: bundle, pid: pid, token: token)!
        var commands = [String]()
        var destination = 0.0
        for sample in VideoSwipe.cases {
            destination += try sample.seconds()
            let seek = WebVideo.seekScript(bundle: bundle, pid: pid, matching: state, to: destination)!
            commands.append("[\(sample.units),\(sample.speed),\(sample.expected),\(expression(seek))]")
        }
        let html = """
        <!DOCTYPE html>
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; media-src file:; script-src 'unsafe-inline'">
        <video muted playsinline width="320" height="180" src="silent.mp4"></video>
        <pre id="report"></pre>
        <script>
        const log = line => document.querySelector('#report').append(line+'\\n');
        const read = \(read), commands = [\(commands.joined(separator: ","))];
        let v = document.querySelector('video');
        const check = (condition, reason) => { if (!condition) throw Error(reason); };
        async function play() {
          v.muted = true;
          v.playbackRate = 0.5;
          await v.play();
          check(v.readyState >= 2 && v.duration >= 119 && !v.paused, 'playback failed');
        }
        // Let the media process finish each asynchronous seek before Chrome's
        // virtual time jumps straight to the next long-lived cleanup timer.
        const pending = setInterval(() => {}, 4);
        (async () => {
          await play();
          let forward = '';
          for (const [units, speed, expected, seek] of commands) {
            const before = v.currentTime;
            check(read().startsWith('\(token.uuidString),'), 'read '+units);
            const moved = new Promise(resolve => v.addEventListener('seeked',resolve,{once:true}));
            check(seek() === 'ok', 'seek '+units);
            await moved;
            const delta = v.currentTime - before;
            check(Math.abs(delta-expected)<0.8, 'unexpected delta '+delta);
            if (units === 25) forward = delta.toFixed(2);
            else if (units === -25) log('PASS: Chrome ±25% at '+speed+' widths/s -> +'+forward+'s / '+delta.toFixed(2)+'s');
            else log('PASS: Chrome '+units+'% -> '+delta.toFixed(2)+'s');
          }
          const stale = commands[0][3];
          check(read(), 'capture before pause');
          v.pause();
          const frozen = v.currentTime;
          check(!stale() && !read() && v.currentTime===frozen,'paused video');
          log('PASS: Chrome pause');
          await play();
          check(read(),'capture before switch');
          v.pause();
          v.replaceWith(v.cloneNode());
          v = document.querySelector('video');
          await play();
          check(!stale() && v.currentTime<1 && read(), 'replacement video');
          v.pause();
          log('PASS: Chrome replacement');
          log('COMPLETE');
        })().catch(error=>log('FAIL: '+error.message)).finally(()=>clearInterval(pending));
        </script>
        """
        try html.write(to: folder.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
    }
}
