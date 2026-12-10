///|
/// The ticket or wiki page an attachment belongs to.
pub(all) enum Target {
  /// The ticket with this number.
  Ticket(Int32)
  /// The wiki page with this name, such as `WikiStart` or `Guide/Install`.
  Wiki(String)
}

///|
/// The attachments of `target`, each as `{filename, description, size, time, author}` for a ticket
/// and as `{filename}` alone for a wiki page, because TracXMLRPC answers only the paths of a page's attachments.
///
/// # Raises
/// `TracError` as `@trac.call` does.
pub async fn list(
  trac : @trac.Trac,
  target : Target,
) -> Array[Json] raise @trac.TracError {
  match target {
    Ticket(id) => {
      let json = trac |> @trac.call("ticket.listAttachments", [Json(id)])
      guard json is Array(rows) else {
        raise @trac.unexpected("ticket.listAttachments")
      }
      rows.map(ticket_attachment_of)
    }
    Wiki(page) => {
      let json = trac |> @trac.call("wiki.listAttachments", [Json(page)])
      guard json is Array(paths) else {
        raise @trac.unexpected("wiki.listAttachments")
      }
      paths.map(path => wiki_attachment_of(page, path))
    }
  }
}

///|
/// Room for the JSON-RPC reply around the content, a fault reply included,
/// whose message quotes the page and the filename with every non-ASCII
/// character escaped to six bytes.
let reply_allowance : Int64 = 65536L

///|
/// The reply bytes that can hold an attachment of `max_size` bytes.
/// TracXMLRPC sends the content as `b64encode` text, which has no line breaks,
/// so the content takes exactly its base64 length and the allowance covers the rest.
/// It saturates where the arithmetic would overflow, which no reply can reach.
fn reply_limit_for(max_size : Int64) -> Int64 {
  guard max_size < 1L << 60 else { return 9223372036854775807L }
  (max_size + 2L) / 3L * 4L + reply_allowance
}

///|
/// The content of attachment `filename` of `target`.
/// With `max_size`, a reply that cannot hold an attachment of at most that many bytes
/// is refused while it is read, before the rest of it reaches memory.
///
/// # Raises
/// `Fault` with code 404 when there is no such attachment,
/// `TooLarge` with `max_size` as its limit when the attachment is longer than `max_size` bytes,
/// otherwise as `@trac.call` does.
pub async fn get(
  trac : @trac.Trac,
  target : Target,
  filename : String,
  max_size? : Int64,
) -> Bytes raise @trac.TracError {
  let (rpc_method, params) = addressed("get", target, filename)
  let json = match max_size {
    None => trac |> @trac.call(rpc_method, params)
    // Reports the caller's own limit rather than the reply limit derived from it.
    Some(limit) =>
      (trac
      |> @trac.call(rpc_method, params, reply_limit=reply_limit_for(limit))) catch {
        TooLarge(..) => raise TooLarge(limit~)
        error => raise error
      }
  }
  guard @trac.bytes_of(json) is Some(bytes) else {
    raise @trac.unexpected(rpc_method)
  }
  // The reply limit allows for the envelope, so content slightly over
  // `max_size` can still arrive.
  if max_size is Some(limit) && bytes.length().to_int64() > limit {
    raise TooLarge(limit~)
  }
  bytes
}

///|
/// Stores the `size` bytes `content` yields as attachment `filename` of `target` and returns the filename Trac stored it under.
/// Unless `replace` is set, Trac keeps an existing attachment of the same name and stores the new one
/// under a numbered name, such as `a.2.bin` for `a.bin`.
/// `content` stays the caller's to close, and is read a chunk at a time as it is sent.
///
/// # Raises
/// `Fault` when there is no such ticket or page or the user may not attach to it,
/// otherwise as `@trac.call_with_binary` does, whatever `content` raises included.
pub async fn put(
  trac : @trac.Trac,
  target : Target,
  filename : String,
  content : &@io.Reader,
  size : Int64,
  description~ : String = "",
  replace~ : Bool = false,
) -> String {
  let (rpc_method, owner) = match target {
    Ticket(id) => ("ticket.putAttachment", Json(id))
    // putAttachmentEx rather than putAttachment, because only it takes a description and `replace`.
    Wiki(page) => ("wiki.putAttachmentEx", Json(page))
  }
  let json = trac
    |> @trac.call_with_binary(
      rpc_method,
      before=[owner, Json(filename), Json(description)],
      content,
      size,
      after=[Json(replace)],
    )
  guard json is String(stored) else { raise @trac.unexpected(rpc_method) }
  stored
}

///|
/// Deletes attachment `filename` of `target`.
///
/// # Raises
/// `Fault` when there is no such attachment or the user may not delete it, otherwise as `@trac.call` does.
pub async fn delete(
  trac : @trac.Trac,
  target : Target,
  filename : String,
) -> Unit raise @trac.TracError {
  let (rpc_method, params) = addressed("delete", target, filename)
  let json = trac |> @trac.call(rpc_method, params)
  guard json is True else { raise @trac.unexpected(rpc_method) }
}

///|
/// The method and parameters that apply `op`, such as `get`, to attachment `filename` of `target`.
fn addressed(
  op : String,
  target : Target,
  filename : String,
) -> (String, Array[Json]) {
  match target {
    Ticket(id) => ("ticket.\{op}Attachment", [Json(id), Json(filename)])
    Wiki(page) => ("wiki.\{op}Attachment", [Json(path_of(page, filename))])
  }
}

///|
/// The wiki methods other than putAttachmentEx name an attachment by one path, the page and the filename joined by `/`.
fn path_of(page : String, filename : String) -> String {
  "\{page}/\{filename}"
}

///|
fn ticket_attachment_of(row : Json) -> Json raise @trac.TracError {
  guard row is Array([filename, description, size, time, author]) else {
    raise @trac.unexpected("ticket.listAttachments")
  }
  {
    "filename": filename,
    "description": description,
    "size": size,
    "time": time,
    "author": author,
  }
}

///|
/// Strips exactly `page` and the slash after it, since a page name may itself hold slashes.
fn wiki_attachment_of(page : String, path : Json) -> Json raise @trac.TracError {
  guard path is String(path) &&
    path.strip_prefix(path_of(page, "")) is Some(filename) else {
    raise @trac.unexpected("wiki.listAttachments")
  }
  { "filename": Json(filename.to_owned()) }
}
