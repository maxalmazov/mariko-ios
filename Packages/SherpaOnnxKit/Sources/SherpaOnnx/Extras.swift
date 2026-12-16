import SherpaOnnxC

extension SherpaOnnxOfflineRecognitionResult {
    /// Recognized tokens, parallel to `timestamps` when the model provides them.
    public var tokenList: [String] {
        guard let arr = result.pointee.tokens_arr else { return [] }
        return (0..<Int(result.pointee.count)).map { i in
            arr[i].map { String(cString: $0) } ?? ""
        }
    }
}
