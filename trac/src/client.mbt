///|
/// A client for one Trac project, logged in as one user.
/// The fields are private so that nothing outside this package can read the credentials.
pub struct Trac {
  priv endpoint : Endpoint
  priv authorization : String
}

///|
/// Creates a client for the Trac project at `endpoint`, e.g. `https://example.com/trac/project`,
/// that logs in with HTTP Basic authentication.
///
/// # Raises
/// `Transport` when `endpoint` is not an http(s) URL, without echoing it;
/// `InvalidArgument` when `username` contains `:`, which Basic authentication cannot carry.
///
/// ```mbt check
/// test {
///   let trac = @trac.new(
///     endpoint="https://trac.example.com/project",
///     username="alice",
///     password="...",
///   )
///   ignore(trac)
///   try
///     @trac.new(
///       endpoint="ftp://trac.example.com",
///       username="alice",
///       password="...",
///     )
///   catch {
///     Transport(..) => ()
///     error => fail(error.to_json().stringify())
///   } noraise {
///     _ => fail("an endpoint that is not http(s) must be rejected")
///   }
/// }
/// ```
pub fn new(
  endpoint~ : String,
  username~ : String,
  password~ : String,
) -> Trac raise TracError {
  guard Endpoint::parse(endpoint) is Some(endpoint) else {
    raise Transport(message="endpoint must be http(s)://host[:port][/path]")
  }
  guard !username.contains(":") else {
    raise InvalidArgument(message="the username must not contain `:`")
  }
  let token = @base64.encode(@utf8.encode("\{username}:\{password}"))
  { endpoint, authorization: "Basic \{token}", }
}

///|
/// Low-level escape hatch for RPC methods the typed functions do not cover.
/// Calls `rpc_method` with `params` and returns its result, with datetimes as ISO 8601 text.
///
/// # Raises
/// `Fault` when Trac reports an error, `Http` when the answer's status is not 200,
/// `Decode` when the answer is not a JSON-RPC reply, and `Transport` on any other failure.
pub async fn call(
  trac : Trac,
  rpc_method : String,
  params : Array[Json],
) -> Json raise TracError {
  let data = @utf8.encode(envelope(rpc_method, params).stringify())
  let (status, text) = trac.exchange(
    data.length().to_int64(),
    body => body.write(data),
    (response, reply) => (response.code, read_reply(reply)),
  ) catch {
    error => raise transport_failure(error)
  }
  interpret(status, text)
}

///|
/// Keeps a failure the SDK raised itself apart from a broken connection, such
/// as `TooLarge` for a limit the caller set, because each reports differently.
fn transport_failure(error : Error) -> TracError {
  match error {
    Fault(..) as e => e
    Http(..) as e => e
    Decode(..) as e => e
    Transport(..) as e => e
    InvalidArgument(..) as e => e
    TooLarge(..) as e => e
    _ => Transport(message="\{error}")
  }
}

///|
/// A failure of a reader or writer the caller handed in, carried through an
/// exchange so that it reaches the caller unchanged instead of as `Transport`.
priv suberror CallerFailure {
  CallerFailure(Error)
}

///|
/// Posts a request body of `length` bytes, which `send` writes, and hands the
/// answer to `receive`.
async fn[T] Trac::exchange(
  self : Trac,
  length : Int64,
  send : async (&@io.Writer) -> Unit,
  receive : async (@http.Response, &@io.Reader) -> T,
) -> T {
  let client = @http.Client(self.endpoint.origin, headers={
    "Authorization": self.authorization,
    "Accept": "application/json",
  })
  defer client.close()
  client.request(Post, self.endpoint.rpc_target(), extra_headers={
    "Content-Type": "application/json",
    "Content-Length": length.to_string(),
  })
  send(client)
  let response = client.end_request()
  receive(response, client)
}

///|
/// Counts the bytes as they arrive, `head` included, because a reply need not
/// declare a size that could be checked before reading it.
async fn read_reply(
  reader : &@io.Reader,
  head~ : Bytes = b"",
  limit? : Int64,
) -> String {
  let buffer = Buffer()
  buffer.write_bytesview(head)
  while reader.read_some() is Some(chunk) {
    buffer.write_bytesview(chunk)
    if limit is Some(limit) && buffer.length().to_int64() > limit {
      raise TooLarge(limit~)
    }
  }
  let body : &@io.Data = buffer.to_bytes()
  body.text()
}
