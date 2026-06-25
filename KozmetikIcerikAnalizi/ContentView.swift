import SwiftUI
import UIKit
import FirebaseCore
import FirebaseAuth
import FirebaseFirestore
import Vision

// MARK: - Response Model
struct IngredientWithStatus: Codable {
    let name: String
    let status: String // "riskli" veya "bilinmiyor"
}

struct AnalysisResponse: Codable {
    let status: String
    let ocr_text: String?
    let total_ingredients: Int
    let risk_score: Int
    let risk_label: String
    let risk_ingredients: [String]
    let safe_ingredients: [String]?
    let unknown_ingredients: [String]
    let ingredients_with_status: [IngredientWithStatus]?
}

class KozmetikAnalizService {
    static let baseURL = "http://172.20.10.3:8000"
    
    static func extractText(images: [UIImage], completion: @escaping (Result<String, Error>) -> Void) {
        var allText = ""
        let group = DispatchGroup()
        
        for image in images {
            group.enter()
            recognizeText(from: image) { text in
                if let text = text {
                    allText += text + " "
                }
                group.leave()
            }
        }
        
        group.notify(queue: .main) {
            var cleaned = allText.trimmingCharacters(in: .whitespacesAndNewlines)
            
            let lowerCleaned = cleaned.lowercased()
            
            // 1. "İçindekiler" öncesini kes
            let startKeywords = ["ingredients:", "ingredients", "içindekiler:", "içindekiler", "ingrédients:", "ingrédients", "ingredientes:", "ingredientes"]
            var bestStartIndex: String.Index? = nil
            for kw in startKeywords {
                if let range = lowerCleaned.range(of: kw) {
                    if bestStartIndex == nil || range.upperBound < bestStartIndex! {
                        bestStartIndex = range.upperBound
                    }
                }
            }
            
            if let startIdx = bestStartIndex {
                let distance = lowerCleaned.distance(from: lowerCleaned.startIndex, to: startIdx)
                let actualIndex = cleaned.index(cleaned.startIndex, offsetBy: distance)
                cleaned = String(cleaned[actualIndex...])
            }
            
            // 2. "Uyarılar" sonrasını kes
            let endKeywords = ["uyarı", "dikkat", "warning", "caution", "flammable", "made in", "usage", "kullanım", "batch", "üretim"]
            let currentLower = cleaned.lowercased()
            var bestEndIndex: String.Index? = nil
            for kw in endKeywords {
                if let range = currentLower.range(of: kw) {
                    if bestEndIndex == nil || range.lowerBound < bestEndIndex! {
                        bestEndIndex = range.lowerBound
                    }
                }
            }
            
            if let endIdx = bestEndIndex {
                let distance = currentLower.distance(from: currentLower.startIndex, to: endIdx)
                let actualIndex = cleaned.index(cleaned.startIndex, offsetBy: distance)
                cleaned = String(cleaned[..<actualIndex])
            }
            
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
            
            if cleaned.isEmpty {
                completion(.failure(NSError(domain: "OCRError", code: -1, userInfo: [NSLocalizedDescriptionKey: "Görsellerden yazı okunamadı. Lütfen daha net çekin."])))
                return
            }
            
            completion(.success(cleaned))
        }
    }
    
    private static func recognizeText(from image: UIImage, completion: @escaping (String?) -> Void) {
        guard let cgImage = image.cgImage else {
            completion(nil)
            return
        }
        
        let requestHandler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        let request = VNRecognizeTextRequest { request, error in
            guard let observations = request.results as? [VNRecognizedTextObservation], error == nil else {
                completion(nil)
                return
            }
            
            let text = observations.compactMap {
                $0.topCandidates(1).first?.string
            }.joined(separator: " ")
            
            completion(text)
        }
        
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        
        do {
            try requestHandler.perform([request])
        } catch {
            completion(nil)
        }
    }
    
    static func sendTextToBackend(text: String, completion: @escaping (Result<AnalysisResponse, Error>) -> Void) {
        guard let url = URL(string: "\(baseURL)/analyze") else {
            completion(.failure(NSError(domain: "InvalidURL", code: -1, userInfo: [NSLocalizedDescriptionKey: "Geçersiz URL"])))
            return
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        
        let body: [String: String] = ["ocr_text": text]
        request.httpBody = try? JSONEncoder().encode(body)
        
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config)
        
        session.dataTask(with: request) { data, response, error in
            if let error = error {
                completion(.failure(error))
                return
            }
            
            guard let data = data else {
                completion(.failure(NSError(domain: "NetworkError", code: -2, userInfo: [NSLocalizedDescriptionKey: "Veri alınamadı"])))
                return
            }
            
            if let httpResponse = response as? HTTPURLResponse {
                if httpResponse.statusCode != 200 {
                    if let json = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any],
                       let errorMessage = json["error"] as? String {
                        completion(.failure(NSError(domain: "BackendError", code: httpResponse.statusCode, userInfo: [NSLocalizedDescriptionKey: errorMessage])))
                    } else {
                        let rawResponse = String(data: data, encoding: .utf8) ?? ""
                        completion(.failure(NSError(domain: "BackendError", code: httpResponse.statusCode, userInfo: [NSLocalizedDescriptionKey: "Backend hatası (\(httpResponse.statusCode)): \(rawResponse)"])))
                    }
                    return
                }
            }
            
            do {
                let decodedData = try JSONDecoder().decode(AnalysisResponse.self, from: data)
                completion(.success(decodedData))
            } catch {
                completion(.failure(error))
            }
        }.resume()
    }
}

// MARK: - Main View
struct ContentView: View {
    @State private var images: [UIImage] = []
    @State private var tempImage: UIImage? = nil
    @State private var showImagePicker = false
    @State private var showActionSheet = false
    @State private var imageSourceType: UIImagePickerController.SourceType = .photoLibrary
    @State private var isAnalyzing = false
    @State private var isExtractingText = false
    @State private var analysisResult: AnalysisResponse? = nil
    @State private var errorMessage: String? = nil
    @State private var scannedText: String = ""
    @State private var showTextEditor: Bool = false
    
    var body: some View {
        ZStack {
            LinearGradient(
                gradient: Gradient(colors: [Color.blue.opacity(0.1), Color.purple.opacity(0.1)]),
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
            
            ScrollView {
                VStack(spacing: 24) {
                    headerView
                    imageSectionView
                    actionButtonsView
                    resultSectionView
                }
            }
        }
        .confirmationDialog("Fotoğraf Kaynağı Seçin", isPresented: $showActionSheet, titleVisibility: .visible) {
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button("Fotoğraf Çek (Kamera)") {
                    imageSourceType = .camera
                    showImagePicker = true
                }
            }
            Button("Galeriden Seç") {
                imageSourceType = .photoLibrary
                showImagePicker = true
            }
            Button("İptal", role: .cancel) {}
        }
        .sheet(isPresented: $showImagePicker) {
            ImagePicker(image: $tempImage, sourceType: imageSourceType)
        }
        .onChange(of: tempImage) { newImage in
            if let newImg = newImage {
                if images.count < 2 {
                    images.append(newImg)
                }
                tempImage = nil
            }
        }
        .sheet(isPresented: $showTextEditor) {
            NavigationView {
                VStack {
                    Text("Lütfen metni kontrol edin ve harf hatalarını klavyeyle düzeltin. (Örn: I yerine L okunduysa düzeltmek sonucu %100 kusursuz yapar)")
                        .font(.caption)
                        .foregroundColor(.gray)
                        .padding()
                        
                    TextEditor(text: $scannedText)
                        .padding(8)
                        .background(Color(UIColor.systemGray6))
                        .cornerRadius(8)
                        .padding(.horizontal)
                        
                    Button(action: {
                        showTextEditor = false
                        isAnalyzing = true
                        analysisResult = nil
                        
                        KozmetikAnalizService.sendTextToBackend(text: scannedText) { result in
                            DispatchQueue.main.async {
                                isAnalyzing = false
                                switch result {
                                case .success(let response):
                                    self.analysisResult = response
                                case .failure(let error):
                                    self.errorMessage = error.localizedDescription
                                }
                            }
                        }
                    }) {
                        HStack {
                            Image(systemName: "wand.and.stars")
                            Text("Şimdi Analiz Et")
                        }
                        .font(.headline)
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(Color.green)
                        .cornerRadius(12)
                    }
                    .padding()
                }
                .navigationTitle("Metni Düzenle")
                .navigationBarItems(trailing: Button("Kapat") {
                    showTextEditor = false
                })
            }
        }
    }
}

// MARK: - Subviews (Xcode Rahat Derlesin Diye Parçalara Bölünen Yerler)
extension ContentView {
    
    private var headerView: some View {
        VStack(spacing: 8) {
            Text("🧴")
                .font(.system(size: 60))
            Text("Kozmetik İçerik Analizi")
                .font(.system(size: 28, weight: .bold, design: .rounded))
                .foregroundColor(.primary)
            Text("Ürün etiketini tarayın ve içerikleri analiz edin")
                .font(.subheadline)
                .foregroundColor(.secondary)
            
            Text("💡 Daha iyi sonuç için sadece 'İçindekiler / Ingredients' bölümünü net çekin.")
                .font(.caption)
                .foregroundColor(.orange)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
                .padding(.top, 4)
        }
        .padding(.top, 20)
        .padding(.bottom, 10)
    }
    
    private var imageSectionView: some View {
        Group {
            if !images.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 16) {
                        ForEach(0..<images.count, id: \.self) { index in
                            Image(uiImage: images[index])
                                .resizable()
                                .scaledToFit()
                                .frame(height: 250)
                                .cornerRadius(16)
                                .shadow(color: .black.opacity(0.2), radius: 5, x: 0, y: 5)
                                .overlay(
                                    Button(action: {
                                        images.remove(at: index)
                                    }) {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundColor(.red)
                                            .background(Color.white.clipShape(Circle()))
                                            .font(.title2)
                                    }
                                    .padding(8),
                                    alignment: .topTrailing
                                )
                        }
                    }
                    .padding(.horizontal)
                }
            } else {
                RoundedRectangle(cornerRadius: 16)
                    .fill(
                        LinearGradient(
                            gradient: Gradient(colors: [Color.gray.opacity(0.1), Color.gray.opacity(0.2)]),
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(height: 250)
                    .overlay(
                        VStack(spacing: 12) {
                            Image(systemName: "camera.fill")
                                .font(.system(size: 50))
                                .foregroundColor(.gray)
                                .opacity(0.5)
                            Text("Henüz fotoğraf seçilmedi")
                                .font(.headline)
                                .foregroundColor(.gray)
                        }
                    )
                    .padding(.horizontal)
            }
        }
    }
    
    private var actionButtonsView: some View {
        VStack(spacing: 12) {
            if images.count < 2 {
                Button(action: { showActionSheet = true }) {
                    HStack {
                        Image(systemName: "photo.badge.plus")
                        Text(images.isEmpty ? "Fotoğraf Seç" : "2. Fotoğrafı Ekle")
                    }
                    .font(.headline)
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(Color.blue)
                    .cornerRadius(12)
                    .shadow(radius: 3)
                }
                .padding(.horizontal)
            }
            
            if !images.isEmpty {
                Button(action: {
                    if isAnalyzing { return }
                    isExtractingText = true
                    errorMessage = nil
                    analysisResult = nil
                    
                    KozmetikAnalizService.extractText(images: images) { result in
                        DispatchQueue.main.async {
                            isExtractingText = false
                            switch result {
                            case .success(let text):
                                self.scannedText = text
                                self.showTextEditor = true
                            case .failure(let error):
                                self.errorMessage = error.localizedDescription
                            }
                        }
                    }
                }) {
                    HStack {
                        if isExtractingText || isAnalyzing {
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                .padding(.trailing, 5)
                        } else {
                            Image(systemName: "text.magnifyingglass")
                        }
                        Text(isAnalyzing ? "Analiz Ediliyor..." : (isExtractingText ? "Metin Okunuyor..." : "Okunan Metni Düzenle (\(images.count) Fotoğraf)"))
                    }
                    .font(.headline)
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background((isExtractingText || isAnalyzing) ? Color.gray : Color.green)
                    .cornerRadius(12)
                    .shadow(radius: 3)
                }
                .disabled(isAnalyzing)
                .padding(.horizontal)
            }
        }
    }
    
    private var resultSectionView: some View {
        Group {
            if let result = analysisResult {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Analiz Sonucu")
                        .font(.title2)
                        .bold()
                        .padding(.horizontal)
                    
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Risk Skoru:")
                                .bold()
                            Text("%\(result.risk_score)")
                            Spacer()
                            Text(result.risk_label)
                                .bold()
                                .foregroundColor(result.risk_score > 0 ? .red : .green)
                        }
                        
                        Text("Bulunan İçerik Sayısı: \(result.total_ingredients)")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        
                        if let items = result.ingredients_with_status, !items.isEmpty {
                            Text("İçerik Detayları:")
                                .font(.headline)
                                .padding(.top, 4)
                            
                            ScrollView(.vertical, showsIndicators: false) {
                                VStack(alignment: .leading, spacing: 8) {
                                    ForEach(items, id: \.name) { item in
                                        HStack {
                                            Circle()
                                                .fill(item.status == "riskli" ? Color.red : (item.status == "güvenli" ? Color.green : Color.gray))
                                                .frame(width: 10, height: 10)
                                            Text(item.name)
                                                .font(.body)
                                            Spacer()
                                            Text(item.status == "riskli" ? "Riskli" : (item.status == "güvenli" ? "Güvenli" : "Bilinmiyor"))
                                                .font(.caption)
                                                .bold()
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 4)
                                                .background(item.status == "riskli" ? Color.red.opacity(0.2) : (item.status == "güvenli" ? Color.green.opacity(0.2) : Color.gray.opacity(0.2)))
                                                .foregroundColor(item.status == "riskli" ? .red : (item.status == "güvenli" ? .green : .gray))
                                                .cornerRadius(8)
                                        }
                                        .padding(.vertical, 4)
                                        Divider()
                                    }
                                }
                            }
                            .frame(maxHeight: 300)
                        }
                    }
                    .padding()
                    .background(Color(.secondarySystemBackground))
                    .cornerRadius(16)
                    .padding(.horizontal)
                }
            }
            
            if let error = errorMessage {
                Text(error)
                    .foregroundColor(.red)
                    .padding()
                    .background(Color.red.opacity(0.1))
                    .cornerRadius(12)
                    .padding(.horizontal)
            }
        }
    }
}

// MARK: - Image Picker
struct ImagePicker: UIViewControllerRepresentable {
    @Binding var image: UIImage?
    var sourceType: UIImagePickerController.SourceType
    @Environment(\.presentationMode) var presentationMode
    
    class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let parent: ImagePicker
        init(_ parent: ImagePicker) { self.parent = parent }
        
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey : Any]) {
            if let uiImage = info[.originalImage] as? UIImage { parent.image = uiImage }
            parent.presentationMode.wrappedValue.dismiss()
        }
    }
    
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.delegate = context.coordinator
        picker.sourceType = sourceType
        return picker
    }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
}
