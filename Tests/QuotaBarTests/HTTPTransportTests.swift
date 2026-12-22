import Foundation
import XCTest
@testable import QuotaBarCore

final class HTTPTransportTests: XCTestCase {
    func testHTTPTransportRefusesRedirects() {
        let task = URLSession.shared.dataTask(with: URL(string: "https://example.test/")!)
        let response = HTTPURLResponse(url: URL(string: "https://example.test/")!, statusCode: 302, httpVersion: nil,
                                       headerFields: ["Location": "https://evil.test/"])!
        let exp = expectation(description: "redirect decision")
        NoRedirectDelegate().urlSession(URLSession.shared, task: task, willPerformHTTPRedirection: response,
                                        newRequest: URLRequest(url: URL(string: "https://evil.test/")!)) { followed in
            XCTAssertNil(followed)
            exp.fulfill()
        }
        wait(for: [exp], timeout: 1)
    }

    func testReadsNormalBodiesAndRefusesOversizedOnes() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SizedBody.self]
        let transport = URLSessionTransport(configuration: config)
        let (data, response) = try await transport.send(URLRequest(url: URL(string: "https://example.test/70000")!))
        XCTAssertEqual(data, Data(repeating: 97, count: 70_000))
        XCTAssertEqual(response.statusCode, 200)
        do {
            _ = try await transport.send(URLRequest(url: URL(string: "https://example.test/\(URLSessionTransport.maxBytes + 1)")!))
            XCTFail("oversized body accepted")
        } catch ProviderError.parse {}
    }

    func testSendNeverContactsARedirectTarget() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SizedBody.self]
        SizedBody.hosts = []
        // A stubbed protocol makes a refused redirect fail; a real server's 3xx is returned.
        _ = try? await URLSessionTransport(configuration: config)
            .send(URLRequest(url: URL(string: "https://example.test/redirect")!))
        XCTAssertEqual(SizedBody.hosts, ["example.test"])
    }
}

/// Answers with as many bytes as the URL's last path component says; "redirect" points to another host.
private final class SizedBody: URLProtocol {
    static var hosts: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        Self.hosts.append(url.host!)
        if url.lastPathComponent == "redirect" {
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil,
                                           headerFields: ["Location": "https://evil.test/5"])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: "https://evil.test/5")!), redirectResponse: response)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(repeating: 97, count: Int(url.lastPathComponent)!))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
