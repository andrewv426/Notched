/// The tools macOS ships that see what an app may not: `ps`, `top` and `nettop` report every
/// process, root's included. Only their text is read here.
public enum ProcessText {
    public struct Row: Equatable, Sendable {
        public let pid: Int32
        public let cpu: Double
        public let command: String
    }

    /// `ps -Axwwo pid=,time=,comm=`: the time as `[[days-]hours:]minutes:seconds`.
    public static func ps(_ output: String) -> [Row] {
        output.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard fields.count == 3, let pid = Int32(fields[0]), let cpu = seconds(fields[1]) else { return nil }
            return Row(pid: pid, cpu: cpu, command: String(fields[2].drop { $0 == " " }))
        }
    }

    /// `top -l 1 -stats pid,mem`: a summary, a `PID MEM` header, then the footprint of each process
    /// as `1285M`, in 1024s, with a `+` or `-` when it has just changed.
    public static func top(_ output: String) -> [(pid: Int32, footprint: Double)] {
        output.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ")
            guard fields.count == 2, let pid = Int32(fields[0]) else { return nil }
            var size = fields[1]
            while size.last == "+" || size.last == "-" { size = size.dropLast() }
            guard let unit = size.last, let power = ["B", "K", "M", "G", "T"].firstIndex(of: unit),
                  let number = Double(size.dropLast()) else { return nil }
            return (pid, number * Double(1 << (10 * power)))
        }
    }

    /// `nettop -L 1 -x -n -J bytes_in,bytes_out`: a header, then for each process `name.pid,in,out,`
    /// followed by its connections, `tcp4 here<->there,in,out,`. A name may hold dots, spaces and commas.
    public static func nettop(_ output: String) -> [(pid: Int32, connections: [String: Carried])] {
        var rows: [(pid: Int32, connections: [String: Carried])] = []
        for line in output.split(separator: "\n") {
            let fields = line.split(separator: ",")
            guard fields.count >= 3, let received = Double(fields[fields.count - 2]),
                  let sent = Double(fields[fields.count - 1]) else { continue }
            let name = fields[fields.count - 3]
            if name.contains("<->") {
                guard !rows.isEmpty else { continue }
                // listening sockets can share both ends
                let same = rows[rows.count - 1].connections[String(name)] ?? Carried(received: 0, sent: 0)
                rows[rows.count - 1].connections[String(name)] = Carried(received: same.received + received, sent: same.sent + sent)
            } else if let pid = name.split(separator: ".").last.flatMap({ Int32($0) }) {
                rows.append((pid, [:]))
            }
        }
        return rows
    }

    private static func seconds(_ text: Substring) -> Double? {
        var total = 0.0
        for (part, scale) in zip(text.split(whereSeparator: { $0 == ":" || $0 == "-" }).reversed(), [1.0, 60, 3600, 86400]) {
            guard let number = Double(part) else { return nil }
            total += number * scale
        }
        return total
    }

    /// The app a process counts toward. A program inside a bundle is that app, its outermost one, so
    /// helpers fold in and an app opened from a terminal stays itself. A loose program (a WebKit
    /// service, a compiler) counts toward the app `responsible` for it, and failing that is itself.
    public static func app(of path: String, responsible: String? = nil) -> String {
        func bundle(_ path: String) -> String? {
            path.split(separator: "/").first { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) }
        }
        let owner = responsible ?? path
        return bundle(path) ?? bundle(owner) ?? owner.split(separator: "/").last.map(String.init) ?? owner
    }
}
