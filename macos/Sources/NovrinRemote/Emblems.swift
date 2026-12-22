import NovrinUI

extension Emblem {
    /// A glass screen with a pointer in it: a computer in your hands.
    static let remote = Emblem(light: 0xFFD0E4, middle: 0xC0286F, dark: 0x5A0E3A, body: Emblem.square, marks: [
        .init("M66 68h108a14 14 0 0 1 14 14v62a14 14 0 0 1-14 14H66a14 14 0 0 1-14-14V82a14 14 0 0 1 14-14ZM96 182h48", stroke: 11, opacity: 0.8),
        .init("M106 88l42 24-19 5-10 18Z"),
    ])
    static let thisComputer = Emblem(light: 0xFFE0A6, middle: 0xD9742A, dark: 0x6B260C, body: Emblem.circle, marks: [
        .init("M62 116c18-28 38-40 58-40s40 12 58 40c-18 28-38 40-58 40s-40-12-58-40Z", stroke: 11),
        .init("M120 98a18 18 0 1 0 .1 0Z"),
    ])
}
