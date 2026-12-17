import Foundation

let usage = """
touchy-cli — tools for the Touchy touchscreen driver

  list                                   all HID digitizers with parsed capabilities
  descriptor <n|vid:pid> | --file <f>    hex dump + parsed descriptor tree
  record <n|vid:pid> <out.ttrace> [--seconds 60] [--no-seize]
                                         record raw reports (Ctrl-C to stop)
  replay <in.ttrace> [--width 1920 --height 1080] [--direct]
  replay --synthetic <tap|doubletap|scroll|longpress|pinch|rotate|swipe3|all>
                                         run the full pipeline offline, print SynthActions
  bench [in.ttrace] [--iterations 100000] [--budget-us 150]
                                         latency benchmark; exits 1 over budget
  capture-gestures [out.json]            record real trackpad gesture events → Tier 2 profile

<n> is the index shown by `list`. Reading devices needs Input Monitoring for your terminal.
"""

var args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { print(usage); exit(0) }
args.removeFirst()

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return v
}
func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i)
    return true
}
func fail(_ s: String) -> Never {
    FileHandle.standardError.write((s + "\n").data(using: .utf8)!)
    exit(2)
}

switch command {
case "list":
    Commands.list()
case "descriptor":
    if let f = option("--file") { Commands.descriptor(file: f) }
    else {
        guard let sel = args.first else { fail("descriptor needs a device index or vid:pid") }
        Commands.descriptor(selector: sel)
    }
case "record":
    let seconds = Double(option("--seconds") ?? "") ?? 3600
    let noSeize = flag("--no-seize")
    guard args.count >= 2 else { fail("record <device> <out.ttrace>") }
    Commands.record(selector: args[0], out: args[1], seconds: seconds, seize: !noSeize)
case "replay":
    let w = Double(option("--width") ?? "") ?? 1920
    let h = Double(option("--height") ?? "") ?? 1080
    let direct = flag("--direct")
    if let s = option("--synthetic") { Replay.synthetic(s, width: w, height: h, direct: direct) }
    else {
        guard let file = args.first else { fail("replay <in.ttrace>") }
        Replay.file(file, width: w, height: h, direct: direct)
    }
case "bench":
    let iterations = Int(option("--iterations") ?? "") ?? 100_000
    let budget = Double(option("--budget-us") ?? "") ?? 150
    exit(Bench.run(file: args.first, iterations: iterations, budgetMicros: budget) ? 0 : 1)
case "capture-gestures":
    CaptureGestures.run(out: args.first)
case "help", "--help", "-h":
    print(usage)
default:
    fail("unknown command \(command)\n\n" + usage)
}
