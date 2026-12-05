///|
/// Default `<script>` element id used by `RabbitaPageEngine` for HTML-safe JSON hydration state.
pub let default_state_element_id : String = "__ciallo_rabbita_state__"

///|
fn json_html_escape_seq(code_unit : UInt16) -> String? {
  match code_unit {
    0x003C => Some("\\u003c") // '<'
    0x003E => Some("\\u003e") // '>'
    0x0026 => Some("\\u0026") // '&'
    0x2028 => Some("\\u2028") // U+2028 Line Separator
    0x2029 => Some("\\u2029") // U+2029 Paragraph Separator
    _ => None
  }
}

///|
/// Escapes a serialized JSON string in a single pass so it can be embedded safely
/// inside an HTML `<script type="application/json">` element without risking
/// `</script>` / `<!--` breakout or JS line-separator syntax errors.
///
/// Escapes `<` (`\u003c`), `>` (`\u003e`), `&` (`\u0026`), `U+2028` (`\u2028`),
/// and `U+2029` (`\u2029`). This function is idempotent and allocates zero extra
/// buffers when the input contains none of the five characters.
pub fn escape_html_json(raw_json : StringView) -> String {
  let len = raw_json.length()
  let mut i = 0
  let mut first_special = -1
  while i < len {
    if json_html_escape_seq(raw_json.code_unit_at(i)) is Some(_) {
      first_special = i
      break
    }
    i = i + 1
  }
  if first_special < 0 {
    return raw_json.to_owned()
  }
  let buf = StringBuilder(capacity=len + 16)
  if first_special > 0 {
    buf.write_view(raw_json[:first_special])
  }
  let mut segment_start = first_special
  let mut j = first_special
  while j < len {
    match json_html_escape_seq(raw_json.code_unit_at(j)) {
      Some(escaped) => {
        if j > segment_start {
          buf.write_view(raw_json[segment_start:j])
        }
        buf.write_string(escaped)
        segment_start = j + 1
      }
      None => ()
    }
    j = j + 1
  }
  if segment_start < len {
    buf.write_view(raw_json[segment_start:len])
  }
  buf.to_string()
}

///|
/// Serializes a `ToJson` value into HTML-safe JSON suitable for `<script type="application/json">`.
pub fn[T : ToJson] serialize_hydration_state(value : T) -> String {
  escape_html_json(value.to_json().stringify())
}

///|
/// Builds `<script id="..." type="application/json">...</script>` containing HTML-safe JSON.
/// Re-applies `escape_html_json` (idempotent fast path) as defense-in-depth against raw input,
/// and falls back to `default_state_element_id` if `element_id` is empty or whitespace.
pub fn hydration_state_script(
  escaped_json : String,
  element_id~ : String = default_state_element_id,
) -> @html.Html {
  let trimmed_id = element_id.trim().to_owned()
  let effective_id = if trimmed_id.is_empty() {
    default_state_element_id
  } else {
    trimmed_id
  }
  let safe = escape_html_json(escaped_json)
  @html.script(id=effective_id, type_="application/json", @html.text(safe))
}
