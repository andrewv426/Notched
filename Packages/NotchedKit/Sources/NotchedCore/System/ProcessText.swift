/// The tools macOS ships that see what an app may not: `ps`, `top` and `nettop` report every
/// process, root's included. Only their text is read here.
public enum ProcessText {
    /// `ps -Axo pid=,time=`: the time as `[[days-]hours:]minutes:seconds`.
    public static func ps(_ output: String) -> [(pid: Int32, cpu: Double)] {
        output.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ")
            guard fields.count == 2, let pid = Int32(fields[0]), let cpu = seconds(fields[1]) else { return nil }
            return (pid, cpu)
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
    /// service, a compiler) counts toward the app `responsible` for it. What is left is macOS's own, as
    /// one, or a program nobody opened from an app, under its own name.
    public static func app(of path: String, responsible: String? = nil) -> String {
        func bundle(_ path: String) -> String? {
            isSystem(path) ? nil : path.split(separator: "/").first { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) }
        }
        if let app = bundle(path) ?? responsible.flatMap(bundle) { return app }
        let owner = responsible.flatMap { isSystem($0) ? nil : $0 } ?? path
        return isSystem(owner) ? system : owner.split(separator: "/").last.map(String.init) ?? owner
    }

    /// The name everything that is part of macOS goes under.
    public static let system = "macOS"

    /// Daemons, agents and the Dock, but not the apps macOS comes with.
    private static func isSystem(_ path: String) -> Bool {
        ["/System/", "/usr/", "/bin/", "/sbin/", "/Library/Apple/"].contains { path.hasPrefix($0) }
            && !["/usr/local/", "/Applications/", "/Finder.app/"].contains { path.contains($0) }
    }
}
