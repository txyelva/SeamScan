// App-native rendering controls. The caller composes this with the actual ScanKit sources.
import Foundation

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for path in CommandLine.arguments.dropFirst(2) {
    let url = URL(fileURLWithPath: path)
    let id = url.deletingPathExtension().lastPathComponent
    try autoreleasepool {
        let image = try ImageFile.load(url)
        let model = Dewarp()
        let mapping = model.mapping(for: image)
        let enhancer = CoreImageEnhancer()
        let scans: [(ScanFilter, String)] = [(.enhanced, "enhanced"), (.grayscale, "gray"), (.blackWhite, "bw")]
        for (filter, label) in scans {
            let filtered = try enhancer.apply(filter, to: image)
            try ImageFile.write(filtered, to: output.appendingPathComponent("\(id)-\(label).png"), format: .png)
            if label == "enhanced", let mapping {
                let mapped = try model.apply(filtered, mapping: mapping)
                try ImageFile.write(mapped, to: output.appendingPathComponent("\(id)-enhanced-native-flat.png"), format: .png)
            }
        }
        if let mapping {
            let mapped = try model.apply(image, mapping: mapping)
            try ImageFile.write(mapped, to: output.appendingPathComponent("\(id)-native-flat.png"), format: .png)
        }
        try ImageFile.write(image, to: output.appendingPathComponent("\(id)-jpeg90.jpg"), format: .jpeg)
        print("NATIVE \(id) mapped=\(mapping != nil) \(image.width)x\(image.height)")
    }
}
