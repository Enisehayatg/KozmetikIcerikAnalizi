//
//  UIImage+Extensions.swift
//  Görsel Optimizasyonu
//

import UIKit

extension UIImage {
    /// Görseli maksimum boyuta göre yeniden boyutlandırır (performans için)
    func resized(toMaxDimension maxDimension: CGFloat) -> UIImage {
        let size = self.size
        
        // Eğer görsel zaten küçükse, değiştirme
        if size.width <= maxDimension && size.height <= maxDimension {
            return self
        }
        
        // Yeni boyutları hesapla (aspect ratio koru)
        let ratio = size.width / size.height
        var newSize: CGSize
        
        if size.width > size.height {
            newSize = CGSize(width: maxDimension, height: maxDimension / ratio)
        } else {
            newSize = CGSize(width: maxDimension * ratio, height: maxDimension)
        }
        
        // Yeniden boyutlandır
        UIGraphicsBeginImageContextWithOptions(newSize, false, 1.0)
        defer { UIGraphicsEndImageContext() }
        
        self.draw(in: CGRect(origin: .zero, size: newSize))
        return UIGraphicsGetImageFromCurrentImageContext() ?? self
    }
}








