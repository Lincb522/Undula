import XCTest
@testable import Qifu

final class RecognizedCacheTests: XCTestCase {
    private func matches(_ path: String) -> Bool {
        RecognizedCache.matches(path.split(separator: "/", omittingEmptySubsequences: false))
    }

    func testChromeEntriesAreDirectChildrenOfKnownCacheFolders() {
        for profile in ["Default", "Profile 2", "Profile 12"] {
            for folder in ["Cache/Cache_Data", "Code Cache/js", "Code Cache/wasm"] {
                for name in ["609e5b44137bd7f6_0", "A1B2C3D4E5F60000_1"] {
                    let path = "Google/Chrome/\(profile)/\(folder)/\(name)"
                    XCTAssertTrue(matches(path), path)
                    XCTAssertTrue(RecognizedCache.requiresChromeClosed(path), path)
                }
            }
        }
    }

    func testChromeLookalikesAreExcluded() {
        let entry = "609e5b44137bd7f6_0"
        let root = "Google/Chrome/Default/Cache/Cache_Data"
        for dir in [
            "Other/Chrome/Default/Cache/Cache_Data", "Google/Chrome Canary/Default/Cache/Cache_Data",
            "Google/Chrome/Profile X/Cache/Cache_Data", "Google/Chrome/Profile -1/Code Cache/js",
            "Google/Chrome/Profile １/Code Cache/js", "Google/Chrome/Guest Profile/Code Cache/js",
            "Google/Chrome/Default/Service Worker/CacheStorage", "Google/Chrome/Default/IndexedDB",
            "Google/Chrome/Default/Code Cache/other", "Google/Chrome/Default/Cache",
            "Google/Chrome/Default/Cache/Cache_Data/index-dir", "Elsewhere/\(root)",
        ] {
            let path = "\(dir)/\(entry)"
            XCTAssertFalse(matches(path), path)
            XCTAssertFalse(RecognizedCache.requiresChromeClosed(path), path)
        }
        for file in ["index", "Cookies", "Preferences", "data.sqlite", "data.db", "index-dir/the-real-index",
                     "609e5b44137bd7fg_1", "609e5b44137bd7f6_2", "609e5b44137bd7f6", "609e5b44137bd7f_0",
                     "609e5b44137bd7f60_0", "\(entry).bak", "\(entry)/child", ".\(entry)"] {
            let path = "\(root)/\(file)"
            XCTAssertFalse(matches(path), path)
            XCTAssertFalse(RecognizedCache.requiresChromeClosed(path), path)
        }
    }

    func testPythonBytecodeRequiresKnownRootAndCacheLayoutOrTag() {
        for file in ["__pycache__/util.pyc", "lib/util.cpython-312.pyc", "lib/data.cpython-39.pyc",
                     "src/__init__.cpython-311.opt-1.pyc",
                     "Python 3.13/pkg/data.cpython-313.opt-2.pyc"] {
            let path = "com.apple.python/Library/\(file)"
            XCTAssertTrue(matches(path), path)
            XCTAssertFalse(RecognizedCache.requiresChromeClosed(path), path)
        }
        for path in ["other/pkg/__pycache__/util.pyc", "other/pkg/util.cpython-313.pyc",
                     "com.apple.python/pkg/util.pyc", "com.apple.python/lib/foo.py",
                     "com.apple.python/pkg/util.cpython-3xy.pyc", "com.apple.python/lib/foo.cpython-310.pyc.tmp",
                     "com.apple.python/lib/util.cpython-311.opt-9.pyc", "com.apple.python/pkg/__pycache__/child/x.pyc",
                     "com.apple.python/lib/__pycache__/.pyc", "com.apple.python/.hidden/__pycache__/a.pyc",
                     "com.apple.python/../lib/a.cpython-312.pyc", "com.apple.python/lib/__pycache__/db.sqlite"] {
            XCTAssertFalse(matches(path), path)
            XCTAssertFalse(RecognizedCache.requiresChromeClosed(path), path)
        }
    }
}
