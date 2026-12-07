//// Uploaded files on disk: item photos in `DATA_DIR/photos`, and files
//// (receipts, warranties, manuals) in `DATA_DIR/files`. Each upload gets
//// a new random name, so browsers never show a stale cached copy and a
//// person's file name never touches the disk.

import gleam/bit_array
import gleam/crypto
import gleam/list
import gleam/string
import simplifile

/// Phone photos and scanned PDFs are a few MB; this leaves room without
/// inviting abuse.
pub const max_bytes = 15_000_000

pub fn photos(data_dir: String) -> String {
  data_dir <> "/photos"
}

pub fn files(data_dir: String) -> String {
  data_dir <> "/files"
}

/// The file extension for an image type browsers can show, or `Error`.
pub fn image_extension(content_type: String) -> Result(String, Nil) {
  case content_type {
    "image/jpeg" -> Ok("jpg")
    "image/png" -> Ok("png")
    "image/webp" -> Ok("webp")
    "image/avif" -> Ok("avif")
    _ -> Error(Nil)
  }
}

/// Files can also be PDFs. Only types a browser shows safely on its own
/// are allowed: an uploaded HTML or SVG file could run script on our
/// origin.
pub fn file_extension(content_type: String) -> Result(String, Nil) {
  case content_type {
    "application/pdf" -> Ok("pdf")
    _ -> image_extension(content_type)
  }
}

pub fn content_type(file: String) -> String {
  case string.split(file, ".") |> list.last {
    Ok("pdf") -> "application/pdf"
    Ok("png") -> "image/png"
    Ok("webp") -> "image/webp"
    Ok("avif") -> "image/avif"
    _ -> "image/jpeg"
  }
}

/// A file name we made: anything else (`..`, slashes) is refused before
/// touching the disk.
pub fn is_valid_name(file: String) -> Bool {
  file != ""
  && string.to_graphemes(file)
  |> list.all(fn(c) {
    string.contains("abcdefghijklmnopqrstuvwxyz0123456789-_.", c)
  })
  && !string.starts_with(file, ".")
}

/// Writes the upload into `directory` and returns its new file name.
pub fn save(
  directory: String,
  bits: BitArray,
  extension: String,
) -> Result(String, simplifile.FileError) {
  let file =
    crypto.strong_random_bytes(16)
    |> bit_array.base16_encode
    |> string.lowercase
    <> "."
    <> extension
  case simplifile.write_bits(directory <> "/" <> file, bits) {
    Ok(Nil) -> Ok(file)
    Error(error) -> Error(error)
  }
}

pub fn delete(directory: String, file: String) -> Nil {
  case is_valid_name(file) {
    True -> {
      let _ = simplifile.delete(directory <> "/" <> file)
      Nil
    }
    False -> Nil
  }
}

/// `filename*` for `content-disposition`, so "Save as" offers the name
/// the file was uploaded with (RFC 6266). Every byte but letters, digits
/// and `.-_` is percent-encoded, which also keeps quotes and line breaks
/// out of the header.
pub fn disposition(name: String) -> String {
  "inline; filename*=UTF-8''" <> encode(<<name:utf8>>, "")
}

fn encode(bits: BitArray, acc: String) -> String {
  case bits {
    <<byte, rest:bytes>> -> {
      let char = <<byte>>
      let kept =
        { byte >= 0x30 && byte <= 0x39 }
        || { byte >= 0x41 && byte <= 0x5A }
        || { byte >= 0x61 && byte <= 0x7A }
        || byte == 0x2E
        || byte == 0x2D
        || byte == 0x5F
      case kept, bit_array.to_string(char) {
        True, Ok(c) -> encode(rest, acc <> c)
        _, _ -> encode(rest, acc <> "%" <> bit_array.base16_encode(char))
      }
    }
    _ -> acc
  }
}
