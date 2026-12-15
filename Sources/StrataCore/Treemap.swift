// MIT License - Copyright (c) fintonlabs.com
import CoreGraphics

public enum Treemap {
    /// Squarified layout (Bruls, Huizing, van Wijk). Weights must be sorted largest first.
    public static func layout(_ weights: [Double], in rect: CGRect) -> [CGRect] {
        let total = weights.reduce(0, +)
        guard total > 0, rect.width > 0, rect.height > 0 else { return weights.map { _ in .zero } }
        let scale = Double(rect.width * rect.height) / total
        var out: [CGRect] = []
        out.reserveCapacity(weights.count)
        var free = rect
        var i = 0
        while i < weights.count {
            let side = Double(min(free.width, free.height))
            guard side > 0 else { out.append(.zero); i += 1; continue }
            var row: [Double] = []
            var sum = 0.0, worst = Double.infinity
            while i + row.count < weights.count {
                let a = weights[i + row.count] * scale
                let s = sum + a
                let hi = row.first ?? a
                let w = a <= 0 ? .infinity : max(side * side * hi / (s * s), s * s / (side * side * a))
                if !row.isEmpty, w > worst { break }
                row.append(a); sum = s; worst = w
            }
            let thick = CGFloat(sum / side)
            var offset: CGFloat = 0
            for a in row {
                let len = sum > 0 ? CGFloat(a / sum * side) : 0
                out.append(free.width >= free.height
                    ? CGRect(x: free.minX, y: free.minY + offset, width: thick, height: len)
                    : CGRect(x: free.minX + offset, y: free.minY, width: len, height: thick))
                offset += len
            }
            if free.width >= free.height { free.origin.x += thick; free.size.width = max(0, free.width - thick) }
            else { free.origin.y += thick; free.size.height = max(0, free.height - thick) }
            i += row.count
        }
        return out
    }
}
