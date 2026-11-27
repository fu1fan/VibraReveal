import Foundation

/// Display-only envelope. Every source bucket contributes both extrema in source
/// order, so subpixel peaks survive resizing; analytical arrays stay untouched.
public enum PlotEnvelope {
    public static func indices(values:[Double],pixelColumns:Int)->[Int] {
        guard !values.isEmpty else{return []}
        let columns=min(values.count,max(1,pixelColumns))
        guard values.count>columns*2 else{return Array(values.indices)}
        var result=[0];result.reserveCapacity(columns*2+2)
        for column in 0..<columns {
            let start=column*values.count/columns,end=(column+1)*values.count/columns
            var low=start,high=start
            for index in (start+1)..<end {
                if values[index]<values[low] {low=index}
                if values[index]>values[high] {high=index}
            }
            for index in [min(low,high),max(low,high)] where result.last != index {result.append(index)}
        }
        if result.last != values.count-1 {result.append(values.count-1)}
        return result
    }
}
