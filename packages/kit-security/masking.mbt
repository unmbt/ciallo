///|
/// Unicode code-point-safe display masking helpers.
/// Always slices by Unicode scalar values (`Char`), never UTF-16 code units,
/// so emoji and CJK Extension B surrogate pairs are never split or corrupted.

///|
fn to_codepoints(s : StringView) -> Array[Char] {
  let chars : Array[Char] = []
  for ch in s {
    chars.push(ch)
  }
  chars
}

///|
fn mask_codepoints(
  chars : Array[Char],
  head : Int32,
  tail : Int32,
  mask_char : Char,
) -> String {
  let len = chars.length()
  if len == 0 {
    return ""
  }
  let h = if head < 0 { 0 } else { head }
  let t = if tail < 0 { 0 } else { tail }
  let sb = StringBuilder()
  if h + t >= len {
    for ch in chars {
      sb.write_char(ch)
    }
    return sb.to_string()
  }
  for i in 0..<h {
    sb.write_char(chars[i])
  }
  let masked = len - h - t
  for _ in 0..<masked {
    sb.write_char(mask_char)
  }
  for i in (len - t)..<len {
    sb.write_char(chars[i])
  }
  sb.to_string()
}

///|
/// Preserves the first `head` and last `tail` Unicode code points of `s` and replaces every
/// middle code point with `mask_char` (default `'*'`).
pub fn mask_keep(
  s : StringView,
  head~ : Int32,
  tail~ : Int32,
  mask_char~ : Char = '*',
) -> String {
  mask_codepoints(to_codepoints(s), head, tail, mask_char)
}

///|
/// Masks a phone number while keeping recognizable prefix/suffix code points
/// (e.g. `"13812345678"` -> `"138****5678"`).
pub fn mask_phone(phone : StringView, mask_char~ : Char = '*') -> String {
  let chars = to_codepoints(phone)
  let len = chars.length()
  if len == 0 {
    ""
  } else if len == 1 {
    mask_char.to_string()
  } else if len == 2 {
    mask_codepoints(chars, 1, 0, mask_char)
  } else if len <= 4 {
    mask_codepoints(chars, 1, 1, mask_char)
  } else if len <= 7 {
    mask_codepoints(chars, 2, 2, mask_char)
  } else {
    mask_codepoints(chars, 3, 4, mask_char)
  }
}

///|
/// Masks a national ID card number (e.g. `"11010119900307123X"` -> `"110101********123X"`).
pub fn mask_id_card(id_card : StringView, mask_char~ : Char = '*') -> String {
  let chars = to_codepoints(id_card)
  let len = chars.length()
  if len == 0 {
    ""
  } else if len == 1 {
    mask_char.to_string()
  } else if len == 2 {
    mask_codepoints(chars, 1, 0, mask_char)
  } else if len <= 4 {
    mask_codepoints(chars, 1, 1, mask_char)
  } else if len <= 10 {
    mask_codepoints(chars, 2, 2, mask_char)
  } else {
    mask_codepoints(chars, 6, 4, mask_char)
  }
}

///|
/// Masks a bank card number / PAN (e.g. `"6222021234567890123"` -> `"6222***********0123"`).
pub fn mask_bank_card(card : StringView, mask_char~ : Char = '*') -> String {
  let chars = to_codepoints(card)
  let len = chars.length()
  if len == 0 {
    ""
  } else if len == 1 {
    mask_char.to_string()
  } else if len == 2 {
    mask_codepoints(chars, 1, 0, mask_char)
  } else if len <= 4 {
    mask_codepoints(chars, 1, 1, mask_char)
  } else if len <= 8 {
    mask_codepoints(chars, 2, 2, mask_char)
  } else {
    mask_codepoints(chars, 4, 4, mask_char)
  }
}

///|
/// Masks the local part of an email address while preserving `@domain` intact
/// (e.g. `"alice@example.com"` -> `"al***@example.com"`, `"a@x.com"` -> `"*@x.com"`).
pub fn mask_email(email : StringView, mask_char~ : Char = '*') -> String {
  let chars = to_codepoints(email)
  let len = chars.length()
  if len == 0 {
    return ""
  }
  let mut at_idx = -1
  for i in 0..<len {
    if chars[i] == '@' {
      at_idx = i
    }
  }
  if at_idx < 0 {
    if len == 1 {
      return mask_char.to_string()
    } else if len == 2 {
      return mask_codepoints(chars, 1, 0, mask_char)
    } else {
      return mask_codepoints(chars, 1, 1, mask_char)
    }
  }
  let sb = StringBuilder()
  if at_idx == 1 {
    sb.write_char(mask_char)
  } else if at_idx == 2 || at_idx == 3 {
    sb.write_char(chars[0])
    for _ in 1..<at_idx {
      sb.write_char(mask_char)
    }
  } else if at_idx >= 4 {
    sb.write_char(chars[0])
    sb.write_char(chars[1])
    for _ in 2..<at_idx {
      sb.write_char(mask_char)
    }
  }
  for i in at_idx..<len {
    sb.write_char(chars[i])
  }
  sb.to_string()
}

///|
/// Masks a personal name by Unicode code points
/// (e.g. `"张"` -> `"*"`, `"张三"` -> `"张*"`, `"张小明"` -> `"张*明"`, `"欧阳娜娜"` -> `"欧**娜"`).
pub fn mask_name(name : StringView, mask_char~ : Char = '*') -> String {
  let chars = to_codepoints(name)
  let len = chars.length()
  if len == 0 {
    ""
  } else if len == 1 {
    mask_char.to_string()
  } else if len == 2 {
    mask_codepoints(chars, 1, 0, mask_char)
  } else {
    mask_codepoints(chars, 1, 1, mask_char)
  }
}
