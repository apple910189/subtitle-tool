import SwiftUI

/// 全 app 共用的紫白配色，跟 app 圖示（tools/make_icon.swift）同一組顏色。
///
/// 為什麼集中在這裡：字幕、控制列、小圖標、提示框、設定視窗原本各自寫死黑色／橘色，
/// 換風格要一個個找；放一起之後改這裡就全部跟著變，圖示和介面也不會走樣。
enum Theme {
    /// 夜空深紫：面板底色的暗端，深到白字在上面一樣清楚。
    static let night = Color(hex: 0x150636)
    /// 靛紫：面板底色的亮端。
    static let indigo = Color(hex: 0x2E1065)
    /// 主色紫：開關開著、強調。
    static let violet = Color(hex: 0x7C3AED)
    /// 亮紫：小圖標漸層的亮端。
    static let amethyst = Color(hex: 0xA78BFA)
    /// 薰衣草：譯文與次要文字。比白色多一點紫，才分得出原文和譯文。
    static let lavender = Color(hex: 0xD8C8FF)

    /// 面板底色：由深夜紫往右下帶一點靛紫，像圖示背景的夜空。
    /// 透明度由呼叫端用 `.opacity` 控制，所以設定裡的「背景」滑桿照樣有效。
    static let panelGradient = LinearGradient(colors: [night, indigo],
                                              startPoint: .topLeading, endPoint: .bottomTrailing)

    /// 小圖標：要在任何畫面上都找得到，所以用飽和的紫色漸層。
    static let orbGradient = LinearGradient(colors: [amethyst, violet],
                                            startPoint: .topLeading, endPoint: .bottomTrailing)
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}
