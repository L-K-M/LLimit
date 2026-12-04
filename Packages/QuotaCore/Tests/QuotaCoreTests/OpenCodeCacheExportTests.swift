import XCTest
@testable import QuotaCore

final class OpenCodeCacheExportTests: XCTestCase {
  private let header = "day,user,input_tokens,cache_read_tokens,cache_write_5m_tokens,cache_write_1h_tokens"
  private let today = "2026-12-04"

  func testEscapedWorkspaceCSVSpansCalendarMonth() throws {
    let csv = [header,
      #"2026-12-04,"a,b ""quoted""",10,50,20,20"#,
      "2026-11-28,\"two\r\nlines\",10,5,0,5",
      "2026-11-27,earlier-boundary,10000,10000,0,0"
    ].joined(separator: "\r\n")
    let report = try XCTUnwrap(OpenCodeCacheExport.read(Data(csv.utf8), today: today))
    XCTAssertEqual(report.today.cached, 50)
    XCTAssertEqual(report.today.total, 100)
    XCTAssertEqual(report.week.cached, 55)
    XCTAssertEqual(report.week.total, 120)
  }

  func testEmptyValidExportAndMalformedExports() throws {
    let headerOnly = try XCTUnwrap(OpenCodeCacheExport.read(Data((header + "\r\n").utf8), today: today))
    XCTAssertEqual(headerOnly.week.total, 0)
    for csv in ["", header + ",input_tokens",
                header + "\n2026-12-05,user,0,1,2,3", header + "\n2026-11-26,user,1,0,0,0",
                header + "\n2026-12-04,user,0,-1,0,0", header + "\n2026-12-04,user,0,2,1",
                header + "\n2026-12-04,\"oops,1,2,3,4", header + "\n2026-12-04,un\"quoted,1,2,3,4",
                header + "\n2026-12-04,\"closed\"extra,1,0,0,0", header + "\n2026-12-04,user,1.5,0,0,0"] {
      XCTAssertNil(OpenCodeCacheExport.read(Data(csv.utf8), today: today), csv)
    }
  }
}
