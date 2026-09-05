// East Asian Width + Emoji-Presentation + Combining tables.
// Returns the rendered column count of a Unicode code point:
//   0 = combining / zero-width
//   1 = narrow (default for everything not explicitly classified)
//   2 = wide (CJK ideographs, full-width forms, most emoji)
//
// We hand-roll the table rather than embed Unicode's full EastAsianWidth.txt:
// the ranges below cover ~99% of what a terminal user types/displays without
// pulling in ~10 KB of static data. Refine on encountering misclassifications.

interface Range {
  lo: number;
  hi: number;
}

const COMBINING: Range[] = [
  { lo: 0x0300, hi: 0x036F },   // Combining Diacritical Marks
  { lo: 0x0483, hi: 0x0489 },
  { lo: 0x0591, hi: 0x05BD },
  { lo: 0x05BF, hi: 0x05BF },
  { lo: 0x05C1, hi: 0x05C2 },
  { lo: 0x05C4, hi: 0x05C5 },
  { lo: 0x05C7, hi: 0x05C7 },
  { lo: 0x0610, hi: 0x061A },
  { lo: 0x064B, hi: 0x065F },
  { lo: 0x0670, hi: 0x0670 },
  { lo: 0x06D6, hi: 0x06DC },
  { lo: 0x06DF, hi: 0x06E4 },
  { lo: 0x06E7, hi: 0x06E8 },
  { lo: 0x06EA, hi: 0x06ED },
  { lo: 0x0711, hi: 0x0711 },
  { lo: 0x0730, hi: 0x074A },
  { lo: 0x07A6, hi: 0x07B0 },
  { lo: 0x07EB, hi: 0x07F3 },
  { lo: 0x0816, hi: 0x0819 },
  { lo: 0x081B, hi: 0x0823 },
  { lo: 0x0825, hi: 0x0827 },
  { lo: 0x0829, hi: 0x082D },
  { lo: 0x0859, hi: 0x085B },
  { lo: 0x08D4, hi: 0x08E1 },
  { lo: 0x08E3, hi: 0x0902 },
  { lo: 0x093A, hi: 0x093A },
  { lo: 0x093C, hi: 0x093C },
  { lo: 0x0941, hi: 0x0948 },
  { lo: 0x094D, hi: 0x094D },
  { lo: 0x0951, hi: 0x0957 },
  { lo: 0x200B, hi: 0x200F },   // zero-width space, joiners, marks
  { lo: 0x202A, hi: 0x202E },
  { lo: 0x2060, hi: 0x2064 },
  { lo: 0x206A, hi: 0x206F },
  { lo: 0xFE00, hi: 0xFE0F },   // Variation Selectors
  { lo: 0xFEFF, hi: 0xFEFF },   // BOM / zero-width no-break space
  { lo: 0xE0100, hi: 0xE01EF }, // Variation Selectors Supplement
];

const WIDE: Range[] = [
  { lo: 0x1100, hi: 0x115F },   // Hangul Jamo init
  { lo: 0x231A, hi: 0x231B },   // Watch, Hourglass (emoji)
  { lo: 0x2329, hi: 0x232A },   // Angle brackets
  { lo: 0x23E9, hi: 0x23EC },   // emoji
  { lo: 0x23F0, hi: 0x23F0 },
  { lo: 0x23F3, hi: 0x23F3 },
  { lo: 0x25FD, hi: 0x25FE },
  { lo: 0x2614, hi: 0x2615 },
  { lo: 0x2648, hi: 0x2653 },   // Zodiac signs
  { lo: 0x267F, hi: 0x267F },
  { lo: 0x2693, hi: 0x2693 },
  { lo: 0x26A1, hi: 0x26A1 },
  { lo: 0x26AA, hi: 0x26AB },
  { lo: 0x26BD, hi: 0x26BE },
  { lo: 0x26C4, hi: 0x26C5 },
  { lo: 0x26CE, hi: 0x26CE },
  { lo: 0x26D4, hi: 0x26D4 },
  { lo: 0x26EA, hi: 0x26EA },
  { lo: 0x26F2, hi: 0x26F3 },
  { lo: 0x26F5, hi: 0x26F5 },
  { lo: 0x26FA, hi: 0x26FA },
  { lo: 0x26FD, hi: 0x26FD },
  { lo: 0x2705, hi: 0x2705 },
  { lo: 0x270A, hi: 0x270B },
  { lo: 0x2728, hi: 0x2728 },
  { lo: 0x274C, hi: 0x274C },
  { lo: 0x274E, hi: 0x274E },
  { lo: 0x2753, hi: 0x2755 },
  { lo: 0x2757, hi: 0x2757 },
  { lo: 0x2795, hi: 0x2797 },
  { lo: 0x27B0, hi: 0x27B0 },
  { lo: 0x27BF, hi: 0x27BF },
  { lo: 0x2B1B, hi: 0x2B1C },
  { lo: 0x2B50, hi: 0x2B50 },
  { lo: 0x2B55, hi: 0x2B55 },
  { lo: 0x2E80, hi: 0x303E },   // CJK Radicals through CJK Symbols
  { lo: 0x3041, hi: 0x33FF },   // Hiragana, Katakana, CJK Strokes, Enclosed CJK, Compat
  { lo: 0x3400, hi: 0x4DBF },   // CJK Unified Ideographs Extension A
  { lo: 0x4E00, hi: 0x9FFF },   // CJK Unified Ideographs
  { lo: 0xA000, hi: 0xA4CF },   // Yi
  { lo: 0xA960, hi: 0xA97F },   // Hangul Jamo Extended-A
  { lo: 0xAC00, hi: 0xD7A3 },   // Hangul Syllables
  { lo: 0xF900, hi: 0xFAFF },   // CJK Compatibility Ideographs
  { lo: 0xFE10, hi: 0xFE19 },   // Vertical Forms
  { lo: 0xFE30, hi: 0xFE6F },   // CJK Compatibility Forms + Small Forms
  { lo: 0xFF00, hi: 0xFF60 },   // Fullwidth (skip halfwidth FF61-FFDC)
  { lo: 0xFFE0, hi: 0xFFE6 },   // Fullwidth signs
  { lo: 0x16FE0, hi: 0x16FE4 },
  { lo: 0x17000, hi: 0x187F7 }, // Tangut
  { lo: 0x18800, hi: 0x18CD5 },
  { lo: 0x18D00, hi: 0x18D08 },
  { lo: 0x1B000, hi: 0x1B11E },
  { lo: 0x1B150, hi: 0x1B152 },
  { lo: 0x1B164, hi: 0x1B167 },
  { lo: 0x1B170, hi: 0x1B2FB },
  { lo: 0x1F004, hi: 0x1F004 },
  { lo: 0x1F0CF, hi: 0x1F0CF },
  { lo: 0x1F18E, hi: 0x1F18E },
  { lo: 0x1F191, hi: 0x1F19A },
  { lo: 0x1F1E6, hi: 0x1F1FF }, // Regional Indicator (flags)
  { lo: 0x1F200, hi: 0x1F320 }, // Enclosed Ideographic + Misc Symbols
  { lo: 0x1F32D, hi: 0x1F335 },
  { lo: 0x1F337, hi: 0x1F37C },
  { lo: 0x1F37E, hi: 0x1F393 },
  { lo: 0x1F3A0, hi: 0x1F3CA },
  { lo: 0x1F3CF, hi: 0x1F3D3 },
  { lo: 0x1F3E0, hi: 0x1F3F0 },
  { lo: 0x1F3F4, hi: 0x1F3F4 },
  { lo: 0x1F3F8, hi: 0x1F43E },
  { lo: 0x1F440, hi: 0x1F440 },
  { lo: 0x1F442, hi: 0x1F4FC },
  { lo: 0x1F4FF, hi: 0x1F53D },
  { lo: 0x1F54B, hi: 0x1F54E },
  { lo: 0x1F550, hi: 0x1F567 },
  { lo: 0x1F57A, hi: 0x1F57A },
  { lo: 0x1F595, hi: 0x1F596 },
  { lo: 0x1F5A4, hi: 0x1F5A4 },
  { lo: 0x1F5FB, hi: 0x1F64F }, // Emoticons
  { lo: 0x1F680, hi: 0x1F6C5 }, // Transport
  { lo: 0x1F6CC, hi: 0x1F6CC },
  { lo: 0x1F6D0, hi: 0x1F6D2 },
  { lo: 0x1F6D5, hi: 0x1F6D7 },
  { lo: 0x1F6EB, hi: 0x1F6EC },
  { lo: 0x1F6F4, hi: 0x1F6FC },
  { lo: 0x1F7E0, hi: 0x1F7EB },
  { lo: 0x1F90C, hi: 0x1F93A },
  { lo: 0x1F93C, hi: 0x1F945 },
  { lo: 0x1F947, hi: 0x1F9FF },
  { lo: 0x1FA70, hi: 0x1FA74 },
  { lo: 0x1FA78, hi: 0x1FA7A },
  { lo: 0x1FA80, hi: 0x1FA86 },
  { lo: 0x1FA90, hi: 0x1FAA8 },
  { lo: 0x1FAB0, hi: 0x1FAB6 },
  { lo: 0x1FAC0, hi: 0x1FAC2 },
  { lo: 0x1FAD0, hi: 0x1FAD6 },
  { lo: 0x20000, hi: 0x2FFFD }, // CJK Ext B-F
  { lo: 0x30000, hi: 0x3FFFD }, // CJK Ext G+
];

function inRange(cp: number, table: Range[]): boolean {
  // Linear scan — ranges are short, no need for binary search at terminal speeds.
  for (let i = 0; i < table.length; i++) {
    const r = table[i];
    if (cp < r.lo) return false;     // ranges are ascending
    if (cp <= r.hi) return true;
  }
  return false;
}

export function charWidth(cp: number): number {
  if (cp === 0) return 0;
  if (cp < 0x20) return 0;                          // C0 control
  if (cp >= 0x7F && cp < 0xA0) return 0;            // DEL + C1
  if (inRange(cp, COMBINING)) return 0;
  if (inRange(cp, WIDE)) return 2;
  return 1;
}
