import Foundation
import ImageIO

@main
struct AIChatImageRegression {
    static func main() async throws {
        let nat64: [UInt8] = [0, 0x64, 0xff, 0x9b, 0, 0, 0, 0, 0, 0, 0, 0]
        let mapped = [UInt8](repeating: 0, count: 10) + [0xff, 0xff]
        for prefix in [nat64, mapped] {
            precondition(AIChatImageLoader.isPublicIPv6(prefix + [93, 184, 216, 34]))
            for reserved: [UInt8] in [[127, 0, 0, 1], [169, 254, 1, 1], [10, 0, 0, 1], [192, 168, 1, 1]] {
                precondition(!AIChatImageLoader.isPublicIPv6(prefix + reserved))
            }
        }
        precondition(!AIChatImageLoader.isPublicIPv6([UInt8](repeating: 0, count: 15) + [1]))
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        let embedded = try await AIChatImageLoader.thumbnail(.base64(png)) { _ in
            fatalError("埋め込みデータに通信は不要")
        }
        precondition(embedded.width == 1 && embedded.height == 1)
        enum Retry: Error { case requested }
        let loopback = URL(string: "https://127.0.0.1/photo.png")!
        do {
            _ = try await AIChatImageLoader.thumbnail(.remote(loopback)) { link in
                precondition(link == loopback)
                throw Retry.requested
            }
            fatalError("読み込みに失敗した場合は再取得する")
        } catch Retry.requested {}
        do {
            _ = try await AIChatImageLoader.thumbnail(.base64("YWJj")) { _ in
                fatalError("壊れた埋め込みデータを外部に送信しない")
            }
            fatalError("壊れた画像を拒否する")
        } catch let error as URLError {
            precondition(error.code == .cannotDecodeContentData)
        }
        print("PASS: IPv6/NAT64, LAN rejection, private embedded data, retry dispatch")
    }
}
