import Accelerate
import Foundation

/// 大幅滑动下的位移搜寻：最长连续干净匹配带（Build 17，什么值得买真机样本）。
///
/// 动态顶栏（搜索热词每张都变）、iOS 26 液态玻璃悬浮底栏（透出的内容和左侧图标都会变）压在重叠区两端，
/// 冻结的检测器在整段重叠上求平均，被两端污染后判为不重叠；`OverlayBands` 原来的兜底是上下各让出 25% 屏高再找，
/// 两张图滑动超过半屏时，中间剩下的窗口里根本没有真实重叠，兜底和测量都失效。
///
/// 这里不预设栏有多高：在 10%–82% 屏高的每个位移上，逐行比较下一张第 y 行与上一张第 y + shift 行，
/// 找「连续对得上、而且有内容」的最长一段（干净带）。栏只会出现在两端，真实位移的干净带在中间且连续；
/// 错误位移只能靠空白行或零星巧合对上，连续不起来。
/// 只认唯一的答案：另一个明显不同的位移也有差不多长的干净带（周期列表、纯色），就放弃，保持原结果（宁可重复，不丢内容）。
enum CleanBandSearch {
    static let minimumShiftFraction = 0.10
    static let maximumShiftFraction = 0.82
    /// 行签名的列分箱数：整行压成 64 个平均亮度，行方向保持原图分辨率，位移是精确的整数像素
    static let bins = 64
    /// 两行签名的平均差不超过这个值算「对得上」（原图逐像素标准 1.0，分箱平均后只会更小）
    static let signatureThreshold: Float = 1.0
    /// 干净带里有内容的行至少占屏高这么多（且不少于最小重叠）
    static let minimumBandFraction = 0.015
    /// 别的位移离最佳至少这么远（屏高比例）才算「另一个位置」：相邻一两个像素的位移在平滑图片上本来就接近
    static let rivalSeparationFraction = 0.02
    /// 另一个位置的干净带不能超过最佳的这么多倍，否则无法区分（周期内容）
    static let maximumRivalRatio = 0.5
    /// 原图逐像素复核：干净带里至少这么多比例的行完全一致（与 `OverlayBands.minimumInteriorMatch` 相同）
    static let minimumPixelMatch = OverlayBands.minimumInteriorMatch

    struct Match: Equatable {
        /// 下一张第 y 行 = 上一张第 y + shift 行
        var shift: Int
        /// 下一张里连续干净匹配的行
        var band: Range<Int>
        /// 干净带里有内容的行数
        var informativeRows: Int
        /// 最佳与次优（另一个位置）的干净带长度
        var rivalRows: Int
        var confidence: Double
    }

    /// 整行压成 `bins` 个平均亮度（行优先）
    static func signatures(_ plane: LumaPlane, columns: Range<Int>) -> [Float] {
        let count = columns.count
        var result = [Float](repeating: 0, count: plane.height * bins)
        plane.pixels.withUnsafeBufferPointer { pixels in
            result.withUnsafeMutableBufferPointer { out in
                for y in 0..<plane.height {
                    let row = y * plane.width + columns.lowerBound
                    for b in 0..<bins {
                        let start = b * count / bins, end = max(start + 1, (b + 1) * count / bins)
                        var sum = 0
                        for x in start..<end { sum += Int(pixels[row + x]) }
                        out[y * bins + b] = Float(sum) / Float(end - start)
                    }
                }
            }
        }
        return result
    }

    static func search(upper: LumaPlane, lower: LumaPlane, fixed: FixedRegions, minimumOverlap: Int) -> Match? {
        let height = min(upper.height, lower.height)
        guard upper.width == lower.width, height >= 100 else { return nil }
        let columns = 0..<(upper.width - Int(Double(upper.width) * CandidateVerifier.scrollIndicatorFraction))
        let u = signatures(upper, columns: columns), l = signatures(lower, columns: columns)
        let informative = (0..<height).map { lower.rowDetail($0) > 1.0 }
        let lowestShift = max(1, Int(Double(height) * minimumShiftFraction))
        let highestShift = min(height - fixed.top - fixed.bottom - 1, Int(Double(height) * maximumShiftFraction))
        guard highestShift > lowestShift else { return nil }

        // 每个位移上最长的干净带（只数有内容的行）
        var scores = [Int](repeating: 0, count: highestShift + 1)
        var bands = [Range<Int>](repeating: 0..<0, count: highestShift + 1)
        var difference = [Float](repeating: 0, count: height * bins)
        u.withUnsafeBufferPointer { up in
            l.withUnsafeBufferPointer { lp in
                difference.withUnsafeMutableBufferPointer { dp in
                    for shift in lowestShift...highestShift {
                        // 下一张 [fixed.top, height - fixed.bottom - shift) ↔ 上一张 [fixed.top + shift, height - fixed.bottom)
                        let first = fixed.top, end = height - fixed.bottom - shift
                        guard end > first else { continue }
                        let n = (end - first) * bins
                        vDSP_vsub(lp.baseAddress! + first * bins, 1, up.baseAddress! + (first + shift) * bins, 1,
                                  dp.baseAddress!, 1, vDSP_Length(n))
                        vDSP_vabs(dp.baseAddress!, 1, dp.baseAddress!, 1, vDSP_Length(n))
                        var best = 0, bestBand = 0..<0, runStart = -1, runInfo = 0
                        for k in 0..<(end - first) {
                            var mean: Float = 0
                            vDSP_meanv(dp.baseAddress! + k * bins, 1, &mean, vDSP_Length(bins))
                            let y = first + k
                            if mean <= signatureThreshold {
                                if runStart < 0 { runStart = y; runInfo = 0 }
                                if informative[y] { runInfo += 1 }
                                if runInfo > best { best = runInfo; bestBand = runStart..<(y + 1) }
                            } else {
                                runStart = -1
                            }
                        }
                        scores[shift] = best
                        bands[shift] = bestBand
                    }
                }
            }
        }

        guard let bestShift = (lowestShift...highestShift).max(by: { scores[$0] < scores[$1] }) else { return nil }
        let best = scores[bestShift]
        let minimumRows = max(minimumOverlap, Int(Double(height) * minimumBandFraction))
        guard best >= minimumRows else { return nil }
        let separation = max(2, Int(Double(height) * rivalSeparationFraction))
        let rival = (lowestShift...highestShift).filter { abs($0 - bestShift) > separation }.map { scores[$0] }.max() ?? 0
        guard Double(rival) <= maximumRivalRatio * Double(best) else { return nil }

        // 原图逐像素复核干净带
        let band = bands[bestShift]
        var compared = 0, matched = 0
        for y in band where informative[y] {
            compared += 1
            if upper.rowDifference(y + bestShift, lower, y, columns: columns) <= OverlayBands.mismatchThreshold { matched += 1 }
        }
        guard compared >= minimumRows, Double(matched) / Double(compared) >= minimumPixelMatch else { return nil }

        let size = RowSignatureOverlapDetector.ramp(Double(best), from: Double(minimumRows), to: Double(2 * minimumRows))
        let uniqueness = RowSignatureOverlapDetector.ramp(1 - Double(rival) / Double(best), from: 1 - maximumRivalRatio, to: 0.8)
        // 干净带够长、对手明显更短时满分；两项都在及格线上时约 0.6
        let confidence = min(1, 0.6 + 0.4 * min(size, uniqueness))
        return Match(shift: bestShift, band: band, informativeRows: best, rivalRows: rival, confidence: confidence)
    }

    /// 从干净带向两端扫描，量出栏：向上直到对不上的第一行（下一张的顶栏，含动态搜索栏和滚动边缘效果），
    /// 向下直到对不上的第一行（上一张的悬浮底栏）。栏的边界不再受固定比例的栏区限制，滑动超过半屏也量得出。
    /// 同时记下这对图的干净带不能被别的测量裁掉（`keepTop` / `keepBottom`）。
    /// 量出的栏超过 `OverlayBands.zoneFraction` 屏高时不给结果：那不是栏，是整片内容都对不上
    /// （屏幕固定的渐变透过内容，只有渐变平坦的一段逐像素吻合，固定背景样本实测），保持原结果。
    static func measure(upper: LumaPlane, lower: LumaPlane, fixed: FixedRegions, match: Match) -> OverlayBands.Measurement? {
        let height = min(upper.height, lower.height)
        let columns = 0..<(upper.width - Int(Double(upper.width) * CandidateVerifier.scrollIndicatorFraction))
        let shift = match.shift
        func differs(_ lowerY: Int) -> Bool {
            upper.rowDifference(lowerY + shift, lower, lowerY, columns: columns) > OverlayBands.mismatchThreshold
        }
        var top = fixed.top
        var y = match.band.lowerBound - 1
        while y >= fixed.top {
            if differs(y) { top = y + 1; break }
            y -= 1
        }
        var bottom = fixed.bottom
        y = match.band.upperBound
        while y + shift < height - fixed.bottom {
            if differs(y) { bottom = height - (y + shift); break }
            y += 1
        }
        let zone = Int(Double(height) * OverlayBands.zoneFraction)
        guard top <= zone, bottom <= zone else { return nil }
        return OverlayBands.Measurement(top: top, bottom: bottom,
                                        keepTop: match.band.lowerBound,
                                        keepBottom: height - (match.band.upperBound + shift))
    }
}
