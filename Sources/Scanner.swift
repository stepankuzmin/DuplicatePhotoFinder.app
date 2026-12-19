import Photos
import Vision
import AppKit

enum Scanner {
    static func image(_ asset: PHAsset, size: CGSize) -> NSImage? {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.resizeMode = size == PHImageManagerMaximumSize ? .none : .fast
        var output: NSImage?
        PHImageManager.default().requestImage(for:asset,targetSize:size,contentMode:.aspectFit,options:options) {
            image,info in
            if info?[PHImageResultIsDegradedKey] as? Bool != true { output = image }
        }
        return output
    }

    // Return the shift as fractions of the fitted reference, with positive y down.
    static func alignment(_ reference: CGImage, _ candidate: CGImage) -> CGSize? {
        let factor = min(1,1024 / CGFloat(max(reference.width,reference.height)))
        let width = Int(CGFloat(reference.width)*factor), height = Int(CGFloat(reference.height)*factor)
        func sample(_ image: CGImage) -> CGImage? {
            guard let context = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,
                                          space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0) else { return nil }
            let scale = min(CGFloat(width)/CGFloat(image.width),CGFloat(height)/CGFloat(image.height))
            let w = CGFloat(image.width)*scale, h = CGFloat(image.height)*scale
            context.draw(image,in:CGRect(x:(CGFloat(width)-w)/2,y:(CGFloat(height)-h)/2,width:w,height:h))
            return context.makeImage()
        }
        guard let a = sample(reference), let b = sample(candidate) else { return nil }
        let request = VNTranslationalImageRegistrationRequest(targetedCGImage:b)
        do { try VNImageRequestHandler(cgImage:a).perform([request]) }
        catch { return nil }
        guard let shift = request.results?.first?.alignmentTransform,
              abs(shift.tx) < CGFloat(width)/2, abs(shift.ty) < CGFloat(height)/2 else { return nil }
        return CGSize(width:shift.tx/CGFloat(width),height:-shift.ty/CGFloat(height))
    }

    static func analyze(_ image: CGImage, photo: Photo) throws -> Photo {
        var p = photo
        let handler = VNImageRequestHandler(cgImage:image)
        let printRequest = VNGenerateImageFeaturePrintRequest()
        printRequest.revision = VNGenerateImageFeaturePrintRequestRevision2
        try handler.perform([printRequest])
        guard let print = printRequest.results?.first, print.elementType == .float,
              print.elementCount > 0 else { throw Failure("Vision could not compare this photo.") }
        p.vector = print.data
        let beauty = VNCalculateImageAestheticsScoresRequest()
        let horizon = VNDetectHorizonRequest()
        let faces = VNDetectFaceLandmarksRequest()
        let quality = VNDetectFaceCaptureQualityRequest()
        try? handler.perform([beauty,horizon,faces,quality])
        p.aesthetic = beauty.results?.first?.overallScore
        p.horizon = horizon.results?.first.map { Float($0.angle) }
        p.face = quality.results?.max(by: { $0.boundingBox.width < $1.boundingBox.width })?.faceCaptureQuality
        if let face = faces.results?.max(by: { $0.boundingBox.width < $1.boundingBox.width }) {
            p.pose = face.yaw?.floatValue
            p.framing = Float(face.boundingBox.width)
            func openness(_ region: VNFaceLandmarkRegion2D?) -> Float? {
                guard let points = region?.normalizedPoints, !points.isEmpty else { return nil }
                let x = points.map(\.x), y = points.map(\.y)
                let width = x.max()! - x.min()!
                guard width > 0 else { return nil }
                return Float((y.max()! - y.min()!)/width)
            }
            let eyes = [openness(face.landmarks?.leftEye),openness(face.landmarks?.rightEye)].compactMap { $0 }
            if !eyes.isEmpty { p.eyes = eyes.reduce(0,+)/Float(eyes.count) }
            p.mouth = openness(face.landmarks?.innerLips)
        }
        let n = 256
        var pixels = [UInt8](repeating:0,count:n*n)
        pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data:bytes.baseAddress,width:n,height:n,bitsPerComponent:8,
                bytesPerRow:n,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0) else { return }
            context.draw(image,in:CGRect(x:0,y:0,width:n,height:n))
            var sum = 0, clipped = 0
            let values = bytes.bindMemory(to:UInt8.self)
            for y in 1..<(n-1) {
                for i in (y*n+1)..<(y*n+n-1) {
                    let center = Int(values[i])
                    if center < 6 || center > 249 { clipped += 1 }
                    let horizontal = Int(values[i-1]) + Int(values[i+1])
                    let vertical = Int(values[i-n]) + Int(values[i+n])
                    sum += abs(4*center-horizontal-vertical)
                }
            }
            let count = Float((n-2)*(n-2))
            p.sharpness = Float(sum)/count/255
            p.exposure = 1-Float(clipped)/count
        }
        return p
    }

    static func metadata(_ asset: PHAsset) -> Photo {
        Photo(id:asset.localIdentifier,modified:asset.modificationDate,date:asset.creationDate,
              burst:asset.burstIdentifier,latitude:asset.location?.coordinate.latitude,
              longitude:asset.location?.coordinate.longitude,favorite:asset.isFavorite,
              edited:asset.hasAdjustments,aspect:Float(asset.pixelWidth)/Float(max(1,asset.pixelHeight)))
    }
    static func fresh(_ old: Photo?, _ new: Photo) -> Bool {
        guard let old else { return false }
        return old.version == new.version && old.modified == new.modified && old.date == new.date &&
            old.burst == new.burst && old.favorite == new.favorite && old.edited == new.edited &&
            old.latitude == new.latitude && old.longitude == new.longitude && old.aspect == new.aspect
    }

    static func scan(_ db: Store, photos: inout [String: Photo], progress: (String) -> Void) throws -> Int {
        let options = PHFetchOptions()
        options.includeAllBurstAssets = true
        options.includeHiddenAssets = false
        let assets = PHAsset.fetchAssets(with:.image,options:options)
        var missing = Set(photos.keys)
        var failures = 0
        for i in 0..<assets.count {
            if i % 50 == 0 { progress("Checking \(i+1) of \(assets.count)") }
            try autoreleasepool {
                let asset = assets.object(at:i)
                guard !asset.isHidden, !asset.mediaSubtypes.contains(.photoScreenshot) else { return }
                let p = metadata(asset)
                if fresh(photos[p.id],p) { missing.remove(p.id); return }
                progress("Analyzing \(i+1) of \(assets.count)")
                guard let preview = image(asset,size:CGSize(width:1024,height:1024)),
                      let cg = preview.cgImage(forProposedRect:nil,context:nil,hints:nil),
                      let result = try? analyze(cg,photo:p) else { failures += 1; return }
                try db.transaction {
                    try db.put("photo",result,id:p.id)
                    try db.put("dirty",[p.id],id:p.id)
                }
                photos[p.id] = result
                missing.remove(p.id)
            }
        }
        try db.transaction {
            for id in missing {
                try db.remove("photo",id)
                try db.put("dirty",[id],id:id)
                photos.removeValue(forKey:id)
            }
        }
        return failures
    }
}
