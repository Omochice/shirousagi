///|
/// Stands where the content's base64 text goes while the request is framed.
/// The NUL characters keep it from being a filename or description Trac would
/// accept, and `Upload::new` refuses the call outright should one hold it.
let content_mark : String = "\u{0}shirousagi-content\u{0}"

///|
/// Bytes of content encoded per write: whole groups of three, so that only the
/// final write can carry base64 padding.
let upload_chunk : Int32 = 3 * 16384

///|
/// A request whose one binary parameter is streamed: the JSON text before the
/// content's base64, and the JSON text after it.
priv struct Upload {
  prefix : Bytes
  size : Int64
  suffix : Bytes
}

///|
/// Frames a call of `rpc_method` with `before`, then a binary value of `size`
/// bytes, then `after`.
/// The envelope is stringified around a mark and split there, so the framing
/// stays the one `envelope` defines rather than a copy of it.
fn Upload::new(
  rpc_method : String,
  before~ : Array[Json],
  after~ : Array[Json],
  size~ : Int64,
) -> Upload raise TracError {
  guard size >= 0L else {
    raise InvalidArgument(message="the content size must not be negative")
  }
  let binary : Json = { "__jsonclass__": ["binary", Json(content_mark)] }
  let text = envelope(rpc_method, [..before, binary, ..after]).stringify()
  let mark = Json(content_mark).stringify()
  guard text.find(mark) is Some(at) && text.rev_find(mark) == Some(at) else {
    raise InvalidArgument(
      message="a parameter must not hold the text that marks the content",
    )
  }
  {
    prefix: @utf8.encode(text[:at] + "\""),
    size,
    suffix: @utf8.encode("\"" + text[at + mark.length():].to_owned()),
  }
}

///|
/// The Content-Length of the request, counted in bytes rather than characters,
/// since a filename may be any text.
fn Upload::length(self : Upload) -> Int64 {
  self.prefix.length().to_int64() +
  (self.size + 2L) / 3L * 4L +
  self.suffix.length().to_int64()
}

///|
/// Writes the request, reading `content` one chunk at a time.
/// Content that does not end exactly at `size` bytes aborts the request before
/// its suffix, because a body that disagrees with its Content-Length must not
/// reach Trac as a complete request.
/// A failure of `content` is raised as `CallerFailure`, so it is not mistaken
/// for a broken connection.
async fn Upload::send(
  self : Upload,
  out : &@io.Writer,
  content : &@io.Reader,
) -> Unit {
  out.write(self.prefix)
  let chunk = FixedArray::make(upload_chunk, b'\x00')
  let mut sent = 0L
  while true {
    let filled = fill(content, chunk) catch {
      error => raise CallerFailure(error)
    }
    sent += filled.to_int64()
    let ended = filled < upload_chunk
    if sent > self.size || (ended && sent < self.size) {
      raise InvalidArgument(
        message="the content did not match its declared size of \{self.size} bytes",
      )
    }
    out.write(@base64.encode(Bytes::from_array(chunk[:filled])))
    if ended {
      break
    }
  }
  out.write(self.suffix)
}

///|
/// Reads until `buffer` is full or `reader` ends, since a single read may
/// return any amount and the encoding needs whole groups of three.
async fn fill(reader : &@io.Reader, buffer : FixedArray[Byte]) -> Int32 {
  let mut filled = 0
  while filled < buffer.length() {
    let n = reader.read(buffer, offset=filled, max_len=buffer.length() - filled)
    if n == 0 {
      break
    }
    filled += n
  }
  filled
}

///|
/// Calls `rpc_method` with `before`, then the `size` bytes `content` yields as
/// a binary value, then `after`, and returns its result as `call` does.
/// The content is read and sent a chunk at a time, so it never sits in memory whole.
///
/// # Raises
/// Whatever `content` raises, unchanged;
/// `InvalidArgument` when `content` does not yield exactly `size` bytes, aborting the request;
/// otherwise `TracError` as `call` does.
pub async fn call_with_binary(
  trac : Trac,
  rpc_method : String,
  before~ : Array[Json],
  content : &@io.Reader,
  size : Int64,
  after~ : Array[Json],
) -> Json {
  let upload = Upload::new(rpc_method, before~, after~, size~)
  let (status, text) = trac.exchange(
    upload.length(),
    body => upload.send(body, content),
    (response, reply) => (response.code, read_reply(reply)),
  ) catch {
    CallerFailure(error) => raise error
    error => raise transport_failure(error)
  }
  interpret(status, text)
}
