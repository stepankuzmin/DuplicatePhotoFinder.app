import Foundation

struct TileRows {
    let rows: [Range<Int>]
    let height: CGFloat

    init(count: Int, size: CGSize) {
        let limit = min(count, max(1, Int((size.width + 12) / 216)))
        var best = CGFloat.zero
        var rowCount = 1
        var tileHeight: CGFloat = 0
        // Maximize the visible image area after reserving the buttons and row spacing.
        for columns in 1...max(1,limit) {
            let n = (count + columns - 1) / columns
            let width = (size.width + 12) / CGFloat(columns) - 12
            let available = (size.height + 12) / CGFloat(max(1,n)) - 12
            let h = min(width / 1.35, available - 68)
            if h > best {
                best = h
                rowCount = n
                tileHeight = available
            }
        }
        if best < 140 {
            rowCount = (count + max(1,limit) - 1) / max(1,limit)
            tileHeight = 208
        }
        height = tileHeight
        rows = (0..<rowCount).map { row in
            let start = row * (count / rowCount) + min(row,count % rowCount)
            let length = count / rowCount + (row < count % rowCount ? 1 : 0)
            return start..<(start+length)
        }
    }

    func move(_ index: Int, by delta: Int) -> Int {
        guard let row = rows.firstIndex(where:{ $0.contains(index) }),
              rows.indices.contains(row+delta) else { return index }
        let target = rows[row+delta]
        let fraction = (Double(index-rows[row].lowerBound)+0.5)/Double(rows[row].count)
        return target.lowerBound + Int(fraction*Double(target.count))
    }
}
