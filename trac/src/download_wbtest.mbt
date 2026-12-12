///|
/// The reply TracXMLRPC sends for an attachment: `json.dumps` with Python's
/// default separators over unwrapped `b64encode` text, and a trailing line break.
fn python_reply(content : Bytes) -> Bytes {
  let encoded = @base64.encode(content)
  @utf8.encode(
    "{\"result\": {\"__jsonclass__\": [\"binary\", \"\{encoded}\"]}, \"error\": null, \"id\": 1}\n",
  )
}

///|
/// The same reply laid out as MoonBit's `stringify` writes it, which the
/// streaming reader does not recognise.
fn compact_reply(content : Bytes) -> Bytes {
  let reply : Json = {
    "result": { "__jsonclass__": ["binary", Json(@base64.encode(content))] },
    "error": null,
    "id": 1,
  }
  @utf8.encode(reply.stringify())
}

///|
async fn receive(
  reply : Bytes,
  step~ : Int32,
  status~ : Int32 = 200,
  content_length? : Int64,
  max_size? : Int64,
) -> (Received, Bytes) {
  let sink = Collector::new()
  let reader = trickle(reply, step~)
  defer reader.close()
  let received = receive_binary(
    status,
    content_length,
    reader,
    sink,
    rpc_method="wiki.getAttachment",
    id=1,
    max_size?,
  )
  (received, sink.buffer.to_bytes())
}

///|
/// Runs `receive` and answers the `TracError` it raised.
async fn refusal(
  reply : Bytes,
  step~ : Int32,
  status? : Int32,
  content_length? : Int64,
  max_size? : Int64,
) -> TracError {
  try receive(reply, step~, status?, content_length?, max_size?) catch {
    Fault(..) as e => e
    Http(..) as e => e
    Decode(..) as e => e
    Transport(..) as e => e
    InvalidArgument(..) as e => e
    TooLarge(..) as e => e
    error => fail("not a TracError: \{error}")
  } noraise {
    (received, _) => fail("answered \{received.size} bytes")
  }
}

///|
async fn assert_streams(content : Bytes, step~ : Int32) -> Unit {
  let (received, written) = receive(python_reply(content), step~)
  let label = "\{content.length()} bytes in steps of \{step}"
  assert_true(received.streamed, msg=label)
  assert_eq(received.size, content.length().to_int64(), msg=label)
  assert_eq(written, content, msg=label)
}

///|
async test "a binary reply as TracXMLRPC writes it streams into the sink" {
  for size in [0, 1, 2, 3, 4, 5, 6, 7, 100] {
    for step in [1, 2, 3, 4, 5, 7, 4096] {
      assert_streams(sample(size), step~)
    }
  }
}

///|
async test "a binary reply streams across the boundaries of its decoding chunks" {
  let chunk = download_chunk / 4 * 3
  for size in [chunk - 1, chunk, chunk + 1, chunk * 2 + 2] {
    for step in [997, download_chunk - 1, download_chunk + 1, 1 << 20] {
      assert_streams(sample(size), step~)
    }
  }
}

///|
async test "a streamed attachment exactly max_size bytes long is answered" {
  let content = sample(100)
  let (received, written) = receive(
    python_reply(content),
    step=7,
    max_size=100L,
  )
  assert_true(received.streamed)
  assert_eq(written, content)
}

///|
async test "a streamed attachment one byte over max_size is refused before the excess reaches the sink" {
  let sink = Collector::new()
  let reader = trickle(python_reply(sample(100)), step=7)
  defer reader.close()
  try
    receive_binary(
      200,
      None,
      reader,
      sink,
      rpc_method="wiki.getAttachment",
      id=1,
      max_size=99L,
    )
  catch {
    TooLarge(limit~) => assert_eq(limit, 99L)
    error => fail("\{error}")
  } noraise {
    _ => fail("an attachment over max_size was answered")
  }
  assert_true(sink.buffer.length() <= 99, msg="\{sink.buffer.length()}")
}

///|
async test "a Content-Length beyond what max_size allows is refused before the body is read" {
  let sink = Collector::new()
  let body = @io.MemoryReader(_ => fail("the body was read"))
  defer body.close()
  try
    receive_binary(
      200,
      Some(reply_limit_for(10L) + 1L),
      body,
      sink,
      rpc_method="wiki.getAttachment",
      id=1,
      max_size=10L,
    )
  catch {
    TooLarge(limit~) => assert_eq(limit, 10L)
    error => fail("\{error}")
  } noraise {
    _ => fail("an oversized reply was answered")
  }
}

///|
async test "a Content-Length within what max_size allows is read" {
  let reply = python_reply(sample(10))
  let (received, _) = receive(
    reply,
    step=4096,
    content_length=reply.length().to_int64(),
    max_size=10L,
  )
  assert_eq(received.size, 10L)
}

///|
async test "a status other than 200 reads as that status even when its body is too large" {
  let error = refusal(
    python_reply(sample(100)),
    step=4096,
    status=401,
    content_length=1L << 40,
    max_size=1L,
  )
  guard error is Http(status=401) else { fail("\{error}") }
}

///|
async test "a fault reply falls back to the whole reply and reads as the fault" {
  let fault = @utf8.encode(
    "{\"result\": null, \"id\": 1, \"error\": {\"name\": \"JSONRPCError\", \"code\": 404, \"message\": \"Attachment 'wiki:Guide/a.bin' does not exist.\"}}\n",
  )
  for step in [1, 4096] {
    let error = refusal(fault, step~, max_size=1L)
    guard error is Fault(code=404, message~) else { fail("\{error}") }
    assert_eq(message, "Attachment 'wiki:Guide/a.bin' does not exist.")
  }
}

///|
async test "a binary reply laid out otherwise falls back to buffering and still answers its content" {
  let content = sample(1000)
  for step in [1, 5, 4096] {
    let (received, written) = receive(
      compact_reply(content),
      step~,
      max_size=1000L,
    )
    assert_false(received.streamed)
    assert_eq(received.size, 1000L)
    assert_eq(written, content)
  }
}

///|
async test "a fallback reply over max_size is refused" {
  let error = refusal(compact_reply(sample(100)), step=4096, max_size=99L)
  guard error is TooLarge(limit=99L) else { fail("\{error}") }
}

///|
async test "a fallback reply far longer than max_size allows is stopped while it is read" {
  let error = refusal(compact_reply(sample(1_000_000)), step=4096, max_size=10L)
  guard error is TooLarge(limit=10L) else { fail("\{error}") }
}

///|
async test "a fallback reply that is not a binary result is an unknown shape" {
  let reply = @utf8.encode("{\"result\": \"text\", \"error\": null, \"id\": 1}")
  let error = refusal(reply, step=4096)
  guard error is Decode(message~) else { fail("\{error}") }
  assert_eq(message, unexpected("wiki.getAttachment").to_string())
}

///|
async test "a reply cut short anywhere is refused" {
  let reply = python_reply(sample(10))
  let head = binary_reply_head.length()
  let quote = reply.length() - "\"]}, \"error\": null, \"id\": 1}\n".length()
  for
    cut in [
      0,
      head - 1,
      head,
      head + 3,
      head + 4,
      quote - 1,
      quote,
      quote + 1,
      reply.length() - 2,
    ] {
    for step in [1, 4096] {
      let error = refusal(reply[:cut].to_owned(), step~)
      guard error is Decode(..) else { fail("cut at \{cut}: \{error}") }
    }
  }
}

///|
async test "a reply without its final line break is complete" {
  let reply = python_reply(sample(10))
  let (received, _) = receive(reply[:reply.length() - 1].to_owned(), step=3)
  assert_true(received.streamed)
  assert_eq(received.size, 10L)
}

///|
async test "a streamed reply with a malformed tail is refused" {
  let encoded = @base64.encode(sample(10))
  for
    tail in [
      "]}, \"error\": null, \"id\": 2}\n",
      "]}, \"error\": null, \"id\": 1}x",
      "]}, \"error\": {}, \"id\": 1}\n",
      "]}, \"error\": null, \"id\": 1}\n" + " ".repeat(100),
      "]}",
    ] {
    let reply = @utf8.encode(
      "{\"result\": {\"__jsonclass__\": [\"binary\", \"\{encoded}\"\{tail}",
    )
    for step in [1, 4096] {
      let error = refusal(reply, step~)
      guard error is Decode(..) else { fail("\{tail}: \{error}") }
    }
  }
}

///|
async test "a streamed reply whose content is not base64 is refused without quoting it" {
  for text in ["AA*A", "AAA", "AA==AAAA", "AAAAAA==AAAA", "\u{e9}AAA", "AAAA\\"] {
    let reply = @utf8.encode(
      "{\"result\": {\"__jsonclass__\": [\"binary\", \"\{text}\"]}, \"error\": null, \"id\": 1}\n",
    )
    for step in [1, 2, 4096] {
      let error = refusal(reply, step~)
      guard error is Decode(message~) else { fail("\{text}: \{error}") }
      assert_eq(message, unexpected("wiki.getAttachment").to_string())
    }
  }
}

///|
async test "a failure of the sink stays apart from a broken connection" {
  let reader = trickle(python_reply(sample(10)), step=4096)
  defer reader.close()
  try
    receive_binary(
      200,
      None,
      reader,
      FailingWriter::{ },
      rpc_method="wiki.getAttachment",
      id=1,
    )
  catch {
    CallerFailure(Failure(message)) =>
      assert_true(message.contains("disk full"), msg=message)
    error => fail("\{error}")
  } noraise {
    _ => fail("a failing sink was answered")
  }
}

///|
/// A sink that refuses every write.
struct FailingWriter {}

///|
impl @io.Writer for FailingWriter with fn write_once(_, _, offset~, len~) {
  ignore((offset, len))
  fail("disk full")
}

///|
test "the reply limit holds the reply of max_size bytes with only the allowance to spare" {
  for size in [1, 2, 3, 56, 57, 58, 76, 1000, 57 * 1000, 100_000, 3_000_000] {
    let limit = reply_limit_for(size.to_int64())
    let length = python_reply(Bytes::make(size, b'\xff')).length().to_int64()
    assert_true(
      length <= limit,
      msg="\{size} bytes need \{length}, the limit is \{limit}",
    )
    assert_true(
      limit - length < reply_allowance,
      msg="\{size} bytes need \{length}, the limit \{limit} is looser than the allowance",
    )
  }
}

///|
test "the reply limit of the smallest max_size still holds a fault reply" {
  // `json.dumps` escapes every non-ASCII character as `\uXXXX`, six bytes each.
  let page = "\\u3042".repeat(1024)
  let fault = "{\"result\": null, \"id\": 1, \"error\": {\"name\": \"JSONRPCError\", \"code\": 404, \"message\": \"Attachment 'wiki:\{page}/\{String::make(255, 'a')}' does not exist.\"}}\n"
  assert_true(fault.length().to_int64() <= reply_limit_for(1L))
}

///|
test "the reply limit saturates instead of overflowing" {
  assert_eq(reply_limit_for(9223372036854775807L), 9223372036854775807L)
  assert_true(reply_limit_for(1L << 60) > 1L << 60)
}
