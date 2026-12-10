///|
test "an endpoint splits into origin and base path" {
  let plain = Endpoint::parse("http://localhost:8000").unwrap()
  inspect(plain.origin, content="http://localhost:8000")
  inspect(plain.rpc_target(), content="/login/rpc")
  let nested = Endpoint::parse("HTTPS://example.com/trac/project/").unwrap()
  inspect(nested.origin, content="https://example.com")
  inspect(nested.rpc_target(), content="/trac/project/login/rpc")
}

///|
test "unusable endpoints are rejected" {
  for
    endpoint in [
      "ftp://example.com", "example.com", "http://", "https:///trac", "https://user:pass@example.com",
      "https://example.com?x=1", "https://example.com/trac#top",
    ] {
    assert_true(Endpoint::parse(endpoint) is None, msg=endpoint)
  }
}

///|
test "the credentials become one Basic authorization header" {
  let trac = new(
    endpoint="http://localhost:8000",
    username="admin",
    password="admin-password",
  )
  inspect(trac.authorization, content="Basic YWRtaW46YWRtaW4tcGFzc3dvcmQ=")
}

///|
test "a username with a colon is refused because Basic authentication splits on it" {
  try
    new(endpoint="http://localhost:8000", username="a:b", password="p")
  catch {
    InvalidArgument(..) => ()
    error => fail("\{error}")
  } noraise {
    _ => fail("a username with `:` was accepted")
  }
}

///|
async test "a reply without a limit is read in full" {
  let reader = @io.MemoryReader(w => w.write("{\"result\":1}"))
  assert_eq(read_reply(reader), "{\"result\":1}")
}

///|
async test "a reply exactly as long as the limit is read in full" {
  let reader = @io.MemoryReader(w => w.write("abcd"))
  assert_eq(read_reply(reader, limit=4L), "abcd")
}

///|
async test "a reply longer than the limit is refused as too large" {
  let reader = @io.MemoryReader(w => w.write("abcd"))
  try read_reply(reader, limit=3L) catch {
    TooLarge(limit~) => assert_eq(limit, 3L)
    error => fail("\{error}")
  } noraise {
    text => fail("a reply over the limit was read: \{text}")
  }
}

///|
test "a too large reply keeps its case while any other failure becomes a transport failure" {
  guard transport_failure(TooLarge(limit=3L)) is TooLarge(limit=3L) else {
    fail("a too large reply lost its case")
  }
  guard transport_failure(Failure("connection reset")) is Transport(message~) else {
    fail("another failure kept its case")
  }
  assert_true(message.contains("connection reset"), msg=message)
}

///|
async test "a reply counts the bytes read before it against the limit" {
  let within = @io.MemoryReader(w => w.write("cd"))
  assert_eq(read_reply(within, head=b"ab", limit=4L), "abcd")
  let over = @io.MemoryReader(w => w.write("cde"))
  try read_reply(over, head=b"ab", limit=4L) catch {
    TooLarge(limit~) => assert_eq(limit, 4L)
    error => fail("\{error}")
  } noraise {
    text => fail("a reply over the limit was read: \{text}")
  }
}
