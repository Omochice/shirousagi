///|
async fn sent_replace(target : @attachments.Target) -> Json {
  let content = b"\xff\x00x"
  let requests = @stub.record(_ => "a.bin", trac => {
    let reader = @io.MemoryReader(w => w.write(content))
    defer reader.close()
    ignore(@attachments.put(trac, target, "a.bin", reader, 3L))
  })
  guard requests
    is [
      {
        "params": [
          _,
          "a.bin",
          _,
          { "__jsonclass__": ["binary", String(encoded)], .. },
          replace,
        ],
        ..
      },
    ] else {
    fail(Json::array(requests).stringify())
  }
  assert_eq(@base64.decode(encoded), content)
  replace
}

///|
async test "a ticket attachment is put without replacing unless replace is set" {
  assert_eq(sent_replace(Ticket(7)), Json(false))
}

///|
async test "a wiki attachment is put without replacing unless replace is set" {
  assert_eq(sent_replace(Wiki("Guide")), Json(false))
}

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
/// The stand-in Trac lays its reply out as `stringify` does, unlike
/// TracXMLRPC, so the content arrives through the buffered fallback.
async fn get_from_stub(content : Bytes, max_size : Int64) -> Bytes {
  let sink = Collector::{ buffer: Buffer(), }
  ignore(
    @stub.record(
      _ => { "__jsonclass__": ["binary", Json(@base64.encode(content))] },
      trac => {
        let received = @attachments.get(
          trac,
          Wiki("Guide"),
          "a.bin",
          sink,
          max_size~,
        )
        assert_false(received.streamed)
        assert_eq(received.size, content.length().to_int64())
      },
    ),
  )
  sink.buffer.to_bytes()
}

///|
async fn assert_too_large(content : Bytes, max_size : Int64) -> Unit {
  try get_from_stub(content, max_size) catch {
    @trac.TooLarge(limit~) => assert_eq(limit, max_size)
    error => fail("\{error}")
  } noraise {
    _ => fail("an attachment over max_size \{max_size} was answered")
  }
}

///|
async test "get answers an attachment exactly max_size bytes long" {
  let content = Bytes::make(100_000, b'\xff')
  assert_eq(get_from_stub(content, 100_000L), content)
}

///|
async test "get refuses an attachment one byte over max_size" {
  assert_too_large(Bytes::make(100_000, b'\xff'), 99_999L)
}

///|
async test "get stops reading a reply far longer than max_size allows" {
  assert_too_large(Bytes::make(1_000_000, b'\xff'), 10L)
}
