///|
/// Sends `content` through an upload of `ticket.putAttachment` that declares
/// `size` bytes, and returns the upload with the bytes it wrote.
async fn send_upload(content : Bytes, step~ : Int32) -> (Upload, Bytes) {
  let upload = Upload::new(
    "ticket.putAttachment",
    before=[7, "名前.bin", "d"],
    after=[false],
    size=content.length().to_int64(),
  )
  let out = Collector::new()
  let reader = trickle(content, step~)
  defer reader.close()
  upload.send(out, reader) catch {
    error => raise Failure("\{error}; wrote \{out.buffer.length()} bytes")
  }
  (upload, out.buffer.to_bytes())
}

///|
async fn assert_round_trip(content : Bytes, step~ : Int32) -> Unit {
  let (upload, body) = send_upload(content, step~)
  let size = content.length()
  assert_eq(
    body.length().to_int64(),
    upload.length(),
    msg="\{size} bytes in steps of \{step}",
  )
  let request = @json.parse(@utf8.decode(body))
  guard request
    is {
      "method": "ticket.putAttachment",
      "params": [
        Number(7, ..),
        "名前.bin",
        "d",
        { "__jsonclass__": ["binary", String(encoded)], .. },
        False,
      ],
      "id": Number(1, ..),
      ..
    } else {
    fail("\{size} bytes in steps of \{step} sent \{request.stringify()}")
  }
  assert_eq(
    @base64.decode(encoded),
    content,
    msg="\{size} bytes in steps of \{step}",
  )
}

///|
async test "an upload writes exactly its length and decodes back to its content" {
  for size in [0, 1, 2, 3, 4, 5, 6, 7, 1000] {
    for step in [1, 2, 3, 4, 5, 4096] {
      assert_round_trip(sample(size), step~)
    }
  }
}

///|
async test "an upload stays exact across the boundaries of its encoding chunks" {
  for
    size in [
      upload_chunk - 1,
      upload_chunk,
      upload_chunk + 1,
      upload_chunk + 2,
      upload_chunk * 2,
      upload_chunk * 2 + 1,
    ] {
    for step in [1, 1000, upload_chunk + 1, 1 << 20] {
      assert_round_trip(sample(size), step~)
    }
  }
}

///|
test "the encoding chunk is whole groups of three so only the last one pads" {
  assert_eq(upload_chunk % 3, 0)
}

///|
async fn assert_mismatch(content : Bytes, size : Int64) -> Unit {
  let upload = Upload::new(
    "ticket.putAttachment",
    before=[7, "a.bin", ""],
    after=[false],
    size~,
  )
  let out = Collector::new()
  let reader = trickle(content, step=1)
  defer reader.close()
  try upload.send(out, reader) catch {
    InvalidArgument(message~) =>
      assert_eq(
        message,
        "the content did not match its declared size of \{size} bytes",
      )
    error => fail("\{error}")
  } noraise {
    _ => fail("\{content.length()} bytes were sent as \{size}")
  }
  let sent = out.buffer.to_bytes()
  assert_true(
    sent.length().to_int64() < upload.length(),
    msg="an aborted upload wrote all \{upload.length()} bytes",
  )
  assert_false(
    @utf8.decode(sent).has_suffix("],\"id\":1}"),
    msg="an aborted upload wrote its suffix",
  )
}

///|
async test "an upload aborts when the content outgrows its declared size" {
  assert_mismatch(sample(10), 9L)
  assert_mismatch(sample(upload_chunk + 1), upload_chunk.to_int64())
}

///|
async test "an upload aborts when the content ends before its declared size" {
  assert_mismatch(sample(9), 10L)
  assert_mismatch(sample(0), 1L)
  assert_mismatch(sample(upload_chunk), upload_chunk.to_int64() + 1L)
}

///|
async test "a failure reading the content stays apart from a broken connection" {
  let upload = Upload::new("wiki.putAttachmentEx", before=[], after=[], size=3L)
  let content = @io.MemoryReader(w => {
    w.write(b"\x01")
    raise Failure("the disk went away")
  })
  defer content.close()
  try upload.send(Collector::new(), content) catch {
    CallerFailure(Failure(message)) =>
      assert_true(message.contains("the disk went away"), msg=message)
    error => fail("\{error}")
  } noraise {
    _ => fail("a failed read was sent")
  }
}

///|
test "an upload refuses a parameter that holds its content mark" {
  try
    Upload::new(
      "ticket.putAttachment",
      before=[7, Json(content_mark), ""],
      after=[false],
      size=1L,
    )
  catch {
    InvalidArgument(..) => ()
    error => fail("\{error}")
  } noraise {
    _ => fail("a parameter holding the mark was framed")
  }
}

///|
test "an upload refuses a negative size" {
  try Upload::new("ticket.putAttachment", before=[], after=[], size=-1L) catch {
    InvalidArgument(..) => ()
    error => fail("\{error}")
  } noraise {
    _ => fail("a negative size was framed")
  }
}
