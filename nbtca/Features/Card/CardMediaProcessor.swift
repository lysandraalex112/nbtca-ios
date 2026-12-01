import Foundation
import ImageIO
import UniformTypeIdentifiers
import CoreGraphics

nonisolated enum CardMediaProcessor {
    static func prepare(_ data: Data) throws -> Data { try png(decode(data), maxPixels: 2048) }
    private static func decode(_ data: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache:false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,
                kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:2048,
                kCGImageSourceShouldCacheImmediately:true] as CFDictionary) else { throw PhotoProcessingError.invalidImage }
        return image
    }
    static func rotate(_ data: Data) throws -> Data {
        let image = try decode(data)
        let context = try context(width:image.height,height:image.width)
        context.translateBy(x:CGFloat(image.height),y:0); context.rotate(by:.pi / 2)
        context.draw(image,in:CGRect(x:0,y:0,width:image.width,height:image.height))
        guard let output = context.makeImage() else { throw PhotoProcessingError.invalidImage }
        return try png(output,maxPixels:2048)
    }
    static func crop(_ data: Data, geometry: CardCropGeometry) throws -> Data {
        let image = try decode(data)
        let rect = CGRect(x:geometry.x,y:geometry.y,width:geometry.width,height:geometry.height)
            .intersection(CGRect(x:0,y:0,width:image.width,height:image.height))
        guard rect.width >= 1, rect.height >= 1, let cropped = image.cropping(to:rect) else { throw PhotoProcessingError.invalidImage }
        return try png(cropped,maxPixels:1400)
    }
    static func upload(_ data: Data) throws -> (Data,Data) {
        let image = try decode(data)
        let full = try png(image,maxPixels:1600), thumbnail = try png(image,maxPixels:400)
        guard full.count + thumbnail.count <= 4 * 1024 * 1024 else { throw CardError.message("图片处理后仍超过 4MB，请选择较小图片") }
        return (full,thumbnail)
    }
    private static func context(width:Int,height:Int) throws -> CGContext {
        guard let context = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { throw PhotoProcessingError.invalidImage }
        context.interpolationQuality = .high; return context
    }
    private static func png(_ image:CGImage,maxPixels:Int) throws -> Data {
        let scale = min(1,Double(maxPixels) / Double(max(image.width,image.height)))
        let width = max(1,Int(Double(image.width) * scale)), height = max(1,Int(Double(image.height) * scale))
        let context = try context(width:width,height:height)
        context.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
        guard let output = context.makeImage() else { throw PhotoProcessingError.invalidImage }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data,UTType.png.identifier as CFString,1,nil) else { throw PhotoProcessingError.invalidImage }
        CGImageDestinationAddImage(destination,output,nil)
        guard CGImageDestinationFinalize(destination) else { throw PhotoProcessingError.invalidImage }
        return data as Data
    }
}
