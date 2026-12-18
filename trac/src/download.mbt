///|
/// What a call answering a binary value delivered into its sink.
/// `streamed` is false when the reply was not laid out as TracXMLRPC writes it,
/// so it was read whole before its content was decoded.
pub(all) struct Received {
  /// The bytes written to the sink.
  size : Int64
  /// Whether the content was decoded while the reply arrived.
  streamed : Bool
}

///|
/// How TracXMLRPC begins a successful reply whose result is a binary value:
/// `json.dumps` writes the keys in the order `_json_result` inserts them, with
/// Python's default separators.
let binary_reply_head : Bytes = @utf8.encode(
  "{\"result\": {\"__jsonclass__\": [\"binary\", \"",
)

///|
/// Base64 characters read per step of the decoding, a multiple of four so that
/// each step decodes whole groups.
let download_chunk : Int32 = 4 * 16384

///|
/// Room for the JSON-RPC reply around the content, a fault reply included,
/// whose message quotes the page and the filename with every non-ASCII
/// character escaped to six bytes.
let reply_allowance : Int64 = 65536L

///|
/// The reply bytes that can hold a binary result of `max_size` bytes.
/// TracXMLRPC sends the content as `b64encode` text without line breaks, so the
/// content takes exactly its base64 length and the allowance covers the rest.
/// It saturates where the arithmetic would overflow, which no reply can reach.
fn reply_limit_for(max_size : Int64) -> Int64 {
  guard max_size < 1L << 60 else { return 9223372036854775807L }
  let encoded = (max_size + 2L) / 3L * 4L
  encoded + reply_allowance
}

///|
/// Reads the reply to a call whose result is a binary value and writes the
/// content into `sink`.
/// A reply laid out as TracXMLRPC writes it is decoded as it arrives, so only a
/// chunk of it is ever held; any other reply, a fault above all, is read whole
/// under the bound `max_size` allows and interpreted as `call` would.
/// A failure of `sink` is raised as `CallerFailure`.
async fn receive_binary(
  status : Int32,
  content_length : Int64?,
  reply : &@io.Reader,
  sink : &@io.Writer,
  rpc_method~ : String,
  id~ : Json,
  max_size? : Int64,
) -> Received {
  guard status == 200 else { raise Http(status~) }
  if max_size is Some(max_size) &&
    content_length is Some(length) &&
    length > reply_limit_for(max_size) {
    raise TooLarge(limit=max_size)
  }
  let head = read_head(reply)
  guard head == binary_reply_head else {
    receive_buffered(head, reply, sink, rpc_method~, max_size?)
  }
  let (size, rest) = decode_into(reply, sink, rpc_method~, max_size?)
  check_tail(rest, reply, rpc_method~, id~)
  { size, streamed: true, }
}

///|
/// Reads the first bytes of the reply, as many as `binary_reply_head` holds
/// unless the reply ends sooner.
async fn read_head(reply : &@io.Reader) -> Bytes {
  let buffer = FixedArray::make(binary_reply_head.length(), b'\x00')
  let n = fill(reply, buffer)
  Bytes::from_array(buffer[:n])
}

///|
/// Decodes the base64 text up to its closing quote into `sink` and answers the
/// bytes written with what the reply holds after the quote.
/// The size is checked before each write, so content over `max_size` never
/// reaches the sink.
async fn decode_into(
  reply : &@io.Reader,
  sink : &@io.Writer,
  rpc_method~ : String,
  max_size? : Int64,
) -> (Int64, Bytes) {
  let pending = Buffer()
  let mut size = 0L
  let mut padded = false
  async fn write_groups(groups : BytesView) -> Unit {
    guard !padded else { raise unexpected(rpc_method) }
    let content = decode_base64(groups, rpc_method~)
    padded = groups[groups.length() - 1] == b'='
    size += content.length().to_int64()
    if max_size is Some(max_size) && size > max_size {
      raise TooLarge(limit=max_size)
    }
    sink.write(content) catch {
      error => raise CallerFailure(error)
    }
  }

  while reply.read_some(max_len=download_chunk) is Some(chunk) {
    let quote = chunk.find(b"\"")
    let mut text = match quote {
      Some(at) => chunk[:at]
      None => chunk[:]
    }
    // Completing the carried group on its own keeps the rest of the chunk
    // decodable in place, rather than copying it behind the carried bytes.
    if !pending.is_empty() {
      let taken = (4 - pending.length()).min(text.length())
      pending.write_bytesview(text[:taken])
      text = text[taken:]
      if pending.length() == 4 {
        write_groups(pending.to_bytes())
        pending.reset()
      }
    }
    let whole = text.length() / 4 * 4
    if whole > 0 {
      write_groups(text[:whole])
    }
    pending.write_bytesview(text[whole:])
    if quote is Some(at) {
      guard pending.is_empty() else { raise unexpected(rpc_method) }
      break (size, chunk[at + 1:].to_owned())
    }
  } nobreak {
    raise unexpected(rpc_method)
  }
}

///|
/// The parser's message is dropped because it quotes the text, and no part of
/// the body may reach the error.
fn decode_base64(
  groups : BytesView,
  rpc_method~ : String,
) -> Bytes raise TracError {
  let text = @utf8.decode(groups) catch { _ => raise unexpected(rpc_method) }
  @base64.decode(text) catch {
    _ => raise unexpected(rpc_method)
  }
}

///|
/// Bytes of trailing whitespace a reply may carry after its closing brace;
/// TracXMLRPC writes one line break.
let tail_slack : Int32 = 16

///|
/// Checks that the reply ends as TracXMLRPC ends a successful one, with the
/// id the request was sent with.
/// Once the head has matched there is no fallback, so any other ending is a
/// reply this client does not know.
async fn check_tail(
  rest : Bytes,
  reply : &@io.Reader,
  rpc_method~ : String,
  id~ : Json,
) -> Unit {
  let id = id.stringify()
  let ending = @utf8.encode("]}, \"error\": null, \"id\": \{id}}")
  let max_tail = ending.length() + tail_slack
  let tail = Buffer()
  tail.write_bytesview(rest)
  while tail.length() <= max_tail &&
        reply.read_some(max_len=max_tail) is Some(chunk) {
    tail.write_bytesview(chunk)
  }
  let tail = tail.to_bytes()
  guard tail.length() <= max_tail &&
    tail.has_prefix(ending) &&
    tail[ending.length():]
    .iter()
    .all(byte => byte is (b' ' | b'\t' | b'\r' | b'\n')) else {
    raise unexpected(rpc_method)
  }
}

///|
/// Reads the rest of a reply whose first bytes, `head`, departed from the
/// streamed layout, and interprets the whole as `call` would.
async fn receive_buffered(
  head : Bytes,
  reply : &@io.Reader,
  sink : &@io.Writer,
  rpc_method~ : String,
  max_size? : Int64,
) -> Received {
  let text = match max_size {
    None => read_reply(reply, head~)
    // Reports the caller's own limit rather than the reply limit derived from it.
    Some(max_size) =>
      read_reply(reply, head~, limit=reply_limit_for(max_size)) catch {
        TooLarge(..) => raise TooLarge(limit=max_size)
        error => raise error
      }
  }
  guard bytes_of(interpret(200, text)) is Some(content) else {
    raise unexpected(rpc_method)
  }
  let size = content.length().to_int64()
  // The reply limit allows for the envelope, so content slightly over
  // `max_size` can still arrive.
  if max_size is Some(max_size) && size > max_size {
    raise TooLarge(limit=max_size)
  }
  sink.write(content) catch {
    error => raise CallerFailure(error)
  }
  { size, streamed: false, }
}

///|
/// Calls `rpc_method` with `params`, whose result is a binary value such as an
/// attachment's content, and writes the content into `sink`.
/// The content is decoded as the reply arrives, so it never sits in memory whole,
/// unless the reply is laid out otherwise than TracXMLRPC writes it, which
/// `Received::streamed` reports.
/// With `max_size`, content longer than that many bytes is refused before it
/// reaches `sink`; `sink` may still hold the part written before the refusal.
///
/// # Raises
/// Whatever `sink` raises, unchanged;
/// `TooLarge` with `max_size` as its limit when the content is longer than `max_size` bytes;
/// `Decode` when the result is not a binary value or the reply breaks off;
/// otherwise `TracError` as `call` does.
pub async fn call_for_binary(
  trac : Trac,
  rpc_method : String,
  params : Array[Json],
  sink : &@io.Writer,
  max_size? : Int64,
) -> Received {
  let id : Json = 1
  let data = @utf8.encode(envelope(rpc_method, params, id~).stringify())
  trac.exchange(data.length().to_int64(), body => body.write(data), (
    response,
    reply,
  ) => {
    let content_length = response.headers
      .get("Content-Length")
      .bind(value => {
        Some(@string.parse_int64(value, radix=10)) catch {
          _ => None
        }
      })
    receive_binary(
      response.code,
      content_length,
      reply,
      sink,
      rpc_method~,
      id~,
      max_size?,
    )
  }) catch {
    CallerFailure(error) => raise error
    error => raise transport_failure(error)
  }
}
