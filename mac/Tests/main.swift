import Foundation

var failures = 0

func check(_ ok: Bool, _ name: String) {
    print(ok ? "  ok   \(name)" : "  FAIL \(name)")
    if !ok { failures += 1 }
}

print("Updater")
check(Updater.isNewer("1.0.10", than: "1.0.9") && Updater.isNewer("1.1", than: "1.0.9"), "newer")
check(!Updater.isNewer("1.0.1", than: "1.0.1") && !Updater.isNewer("1.0.1", than: "1.1.0"), "same or older")

print("Hotkey")  // same cases as win/src/logic.rs
var h = Hotkey()
check(h.down(0) == .start && h.up(1) == .finish, "hold")
check(h.down(5) == .start && h.up(5.1) == .cancel, "short tap ignored")
check(h.down(5.3) == .start && h.up(5.4) == .none && h.locked, "double tap locks")
check(h.otherKey() == .none, "typing does not stop a locked recording")
check(h.down(9) == .finish && h.up(9.1) == .none && !h.recording, "tap ends lock")
check(h.down(10) == .start && h.otherKey() == .cancel && h.up(11) == .none, "option+key cancels")
check(h.down(20) == .start && h.up(20.1) == .cancel && h.down(21) == .start && h.up(22) == .finish, "slow second press is a hold")

print("Transcriber")
let openAI = Transcriber.request(key: "sk-abc", wav: Data()).0, eleven = Transcriber.request(key: "sk_abc", wav: Data()).0
check(openAI.url?.absoluteString == "https://api.openai.com/v1/audio/transcriptions" && openAI.value(forHTTPHeaderField: "Authorization") == "Bearer sk-abc", "OpenAI key")
check(eleven.url?.absoluteString == "https://api.elevenlabs.io/v1/speech-to-text" && eleven.value(forHTTPHeaderField: "xi-api-key") == "sk_abc", "ElevenLabs key")
let answer = Data(#"{"words":[{"text":"sai"}],"text":" Ch\u00e0o \"b\u1ea1n\". "}"#.utf8)
check((try? Transcriber.text(status: 200, data: answer)) == "Chào \"bạn\".", "answer")
check((try? Transcriber.text(status: 401, data: Data("bad key".utf8))) == nil && (try? Transcriber.text(status: 200, data: Data("<html>".utf8))) == nil, "bad answers")

print("Local model")
check((try? LocalTranscriber.words(#"[{"text":"Chào","start":0.1,"end":0.4},{"text":"\"bạn\".","start":0.5,"end":0.9}]"#)) == ["Chào", "\"bạn\"."], "words")
check((try? LocalTranscriber.words("<html>")) == nil, "bad words")
let temp = FileManager.default.temporaryDirectory.appending(path: "hevi-tests-\(getpid())")
try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
let plain = temp.appending(path: "a"), archive = temp.appending(path: "a.gz"), unpacked = temp.appending(path: "b")
try Data("xin chào".utf8).write(to: plain)
try Process.run(URL(fileURLWithPath: "/usr/bin/gzip"), arguments: ["-k", plain.path]).waitUntilExit()
check((try? LocalModel.unpack(archive, to: unpacked)) != nil && (try? Data(contentsOf: unpacked)) == Data("xin chào".utf8), "unpack")
check((try? LocalModel.unpack(plain, to: unpacked)) == nil && !FileManager.default.fileExists(atPath: unpacked.path), "a damaged file leaves nothing behind")
check((try? LocalModel.matches(plain, "0a")) == false && (try? LocalModel.matches(plain, "8aaecd06d85c7f743d3545e7b865f3053c647591f95919c1c0b003046d4757aa")) == true, "hash")
try FileManager.default.removeItem(at: temp)

print(failures == 0 ? "All passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
