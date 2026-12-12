///|
/// Collects what is written to it.
struct Collector {
  buffer : Buffer
}

///|
impl @io.Writer for Collector with fn write_once(self, buf, offset~, len~) {
  self.buffer.write_bytesview(buf[offset:offset + len])
  len
}

///|
/// Reads an attachment into memory, failing unless its reply took the
/// streaming path, which only a reply laid out as TracXMLRPC writes it takes.
async fn get_bytes(
  trac : @trac.Trac,
  target : @attachments.Target,
  filename : String,
) -> Bytes {
  let sink = Collector::{ buffer: Buffer(), }
  let received = trac |> @attachments.get(target, filename, sink)
  assert_true(received.streamed, msg="\{filename} did not stream")
  assert_eq(received.size, sink.buffer.length().to_int64())
  sink.buffer.to_bytes()
}

///|
/// Attaches `content` from memory, as `@attachments.put` takes a stream.
async fn put_bytes(
  trac : @trac.Trac,
  target : @attachments.Target,
  filename : String,
  content : Bytes,
  description? : String,
  replace? : Bool,
) -> String {
  let reader = @io.MemoryReader(w => w.write(content))
  defer reader.close()
  trac
  |> @attachments.put(
    target,
    filename,
    reader,
    content.length().to_int64(),
    description?,
    replace?,
  )
}

///|
async test "a ticket attachment keeps bytes that are not UTF-8 and is renamed rather than overwritten" {
  let trac = @livetest.admin()
  let id = trac
    |> @tickets.create(
      summary=@livetest.unique("attachment ticket "),
      description="",
    )
  defer @livetest.cleanup(() => trac |> @tickets.delete(id))
  let target : @attachments.Target = Ticket(id)
  let content = b"\xff\x00\xfe"
  inspect(
    trac |> put_bytes(target, "a.bin", content, description="raw"),
    content="a.bin",
  )
  assert_eq(trac |> get_bytes(target, "a.bin"), content)
  inspect(trac |> put_bytes(target, "a.bin", b"\x01"), content="a.2.bin")
  let rows = trac |> @attachments.list(target)
  guard rows
    is [
      {
        "filename": "a.bin",
        "description": "raw",
        "size": Number(3, ..),
        "time": String(time),
        "author": String(_),
        ..
      },
      { "filename": "a.2.bin", .. },
    ] else {
    fail("list lost the attachments or their fields")
  }
  assert_true(time.has_suffix("Z"), msg=time)
  trac |> @attachments.delete(target, "a.2.bin")
  try trac |> get_bytes(target, "a.2.bin") catch {
    @trac.Fault(code~, ..) => assert_eq(code, 404)
    error => fail("expected Fault 404, got \{error}")
  } noraise {
    _ => fail("the deleted attachment is still there")
  }
}

///|
async test "a wiki attachment on a nested page lists by its bare filename" {
  let trac = @livetest.admin()
  let page = @livetest.unique("Shirousagi/Attached")
  trac |> @wiki.put(page, "attached\n")
  defer @livetest.cleanup(() => trac |> @wiki.delete(page))
  let target : @attachments.Target = Wiki(page)
  inspect(trac |> put_bytes(target, "p.bin", b"\xff"), content="p.bin")
  assert_eq(trac |> get_bytes(target, "p.bin"), b"\xff")
  inspect(
    trac |> put_bytes(target, "p.bin", b"\x00", replace=true),
    content="p.bin",
  )
  assert_eq(trac |> get_bytes(target, "p.bin"), b"\x00")
  inspect(
    Json::array(trac |> @attachments.list(target)).stringify(),
    content=(
      #|[{"filename":"p.bin"}]
    ),
  )
  trac |> @attachments.delete(target, "p.bin")
  assert_eq(trac |> @attachments.list(target), [])
}

///|
async test "an attachment larger than one decoding chunk streams back intact" {
  let trac = @livetest.admin()
  let page = @livetest.unique("Shirousagi/Streamed")
  trac |> @wiki.put(page, "streamed\n")
  defer @livetest.cleanup(() => trac |> @wiki.delete(page))
  let target : @attachments.Target = Wiki(page)
  let content = Bytes::makei(200_000, i => (i * 7 + 255).to_byte())
  inspect(trac |> put_bytes(target, "big.bin", content), content="big.bin")
  assert_eq(trac |> get_bytes(target, "big.bin"), content)
}
