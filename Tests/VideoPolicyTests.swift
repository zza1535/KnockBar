import Foundation

@main
enum VideoPolicyTests {
    static func main() {
        for value in [5,10,15] {
            let mode = SeekMode.keys(value)
            precondition(mode.amount(0) == 0)
            precondition(mode.amount(-2) == -Double(value))
            precondition(mode.amount(3 * Double(value)) == 3 * Double(value))
            precondition(mode.amount(80) == -mode.amount(-80))
        }
        precondition(SeekMode.keys(5).amount(14) == 15)
        precondition(SeekMode.keys(5).amount(-24) == -25)
        precondition(SeekMode.keys(5).amount(0.2) == 0)
        precondition(SeekMode.seconds.amount(0.25*60) == 15)
        precondition(SeekMode.seconds.amount(0.5*60) == 30)
        precondition(SeekMode.seconds.amount(.nan) == 0)
        precondition(SeekMode.fixed15.amount(-40) == -15)
        precondition(SeekMode.fixed15.amount(2) == 15)
        precondition(SeekMode.fixed15.amount(0) == 0)
        var attempts: [Double] = []
        func verify(_ first: KBDelivery, _ delta: Double, _ fallback: Bool = true) -> SeekResult {
            attempts = []
            return PlaybackTarget.skip(delta, allowFixed: fallback) { amount in
                attempts.append(amount)
                return attempts.count == 1 ? first : .accepted
            }
        }
        precondition(verify(.accepted, 11) == .sent && attempts == [11])
        precondition(verify(.uncertain, 11) == .failed && attempts == [11])
        precondition(verify(.rejected, -11) == .fixed15 && attempts == [-11, -15])
        precondition(verify(.rejected, 6) == .fixed15 && attempts == [6, 15])
        precondition(verify(.rejected, 15) == .failed && attempts == [15])
        precondition(verify(.rejected, 12, false) == .failed && attempts == [12])
        precondition(VideoControls.supports("com.bilibili.bilibiliPC"))
        precondition(!VideoControls.supports("com.bilibili.bilibiliPC.fake"))
        precondition(VideoControls.supports("com.apple.Safari"))
        precondition(VideoControls.supports("com.google.Chrome"))
        precondition(VideoControls.timelineLabel("视频播放进度"))
        precondition(!VideoControls.timelineLabel("音量进度"))
        precondition(!VideoControls.timelineLabel("Volume"))
        precondition(VideoControls.timePair("01:01 / 1:02:03")?.0 == 61)
        precondition(VideoControls.timePair("01:01 / 1:02:03")?.1 == 3723)
        let clock = VideoControls.clockParts(["00:41", " ", "/", " ", "22:00"])
        precondition(clock?.0 == 41 && clock?.1 == 1320)
        precondition(VideoControls.clockParts(["00:41", "22:00"])?.0 == 41)
        precondition(VideoControls.clockParts(["01:23", "01:02", "04:05"]) == nil)
        for invalid in ["1:92 / 02:00", "4:10/1:00", "00:00 / 00:00", "23 %", "live", "2/36"] {
            precondition(VideoControls.timePair(invalid) == nil)
        }
        for role in ["AXTextField","AXComboBox","AXTextArea","AXMenuItem","AXUnknown","AXButton"] {
            precondition(!VideoControls.safeFocus(role, editable: false))
        }
        precondition(!VideoControls.safeFocus("AXWebArea",editable:true))
        precondition(VideoControls.safeFocus("AXWebArea",editable:false))
        print("Distance, Bilibili key steps, focus checks, time parsing and 15s fallback passed")
    }
}
