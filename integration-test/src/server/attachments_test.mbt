///|
/// A new directory under `TMPDIR`, which `@fs.tmpdir` ignores outside Android
/// and Windows.
async fn scratch_dir() -> String {
  let base = @env.get_env_var("TMPDIR").unwrap_or("/tmp")
  let dir = "\{base.trim_end(chars="/")}/\{@livetest.unique("shirousagi-attachments-")}"
  @fs.mkdir(dir, permission=0o700)
  dir
}

///|
/// Puts a local file, saves it back to another, renames on a second put, refuses content over `max_size`, lists and deletes through `trac_attachments` for the owner `owner`.
async fn round_trip(server : @mcp.Server, owner : Map[String, Json]) -> Unit {
  fn args(fields : Map[String, Json]) -> Json {
    let all = owner.copy()
    for key, value in fields {
      all[key] = value
    }
    Json::object(all)
  }

  let dir = scratch_dir()
  defer @fs.rmdir(dir, recursive=true)
  let source = dir + "/a.bin"
  @fs.write_file(source, b"\xff\x00")
  let put = args({ "path": Json(source) })
  guard succeed(server, "trac_attachments", { "put": put })
    is { "filename": "a.bin", "size": Number(2, ..), .. } else {
    fail("the first put was not stored as a.bin")
  }
  guard succeed(server, "trac_attachments", { "put": put })
    is { "filename": "a.2.bin", .. } else {
    fail("the second put without replace was not renamed to a.2.bin")
  }
  let refused_put = call(server, "trac_attachments", {
    "put": args({ "path": Json(source), "filename": "tiny.bin", "max_size": 1 }),
  })
  assert_true(refused_put.is_error, msg="put sent 2 bytes under max_size 1")
  let saved = dir + "/got.bin"
  guard succeed(server, "trac_attachments", {
      "get": args({ "filename": "a.bin", "path": Json(saved) }),
    })
    is {
      "path": String(written),
      "filename": "a.bin",
      "size": Number(2, ..),
      ..
    } else {
    fail("get did not answer the path it wrote")
  }
  assert_eq(@fs.read_file(written).binary(), b"\xff\x00")
  let again = call(server, "trac_attachments", {
    "get": args({ "filename": "a.bin", "path": Json(saved) }),
  })
  assert_true(again.is_error, msg="a second get replaced \{saved}")
  assert_eq(@fs.read_file(saved).binary(), b"\xff\x00")
  let tiny = dir + "/tiny.bin"
  let refused = call(server, "trac_attachments", {
    "get": args({ "filename": "a.bin", "path": Json(tiny), "max_size": 1 }),
  })
  assert_true(refused.is_error, msg="get wrote 2 bytes under max_size 1")
  assert_false(@fs.exists(tiny), msg="a refused get left \{tiny} behind")
  // Larger than the room the reply bound leaves for the JSON-RPC envelope, so
  // the download itself is stopped rather than refused after it completes.
  let big_source = dir + "/big.bin"
  @fs.write_file(big_source, Bytes::make(200_000, b'\xab'))
  ignore(
    succeed(server, "trac_attachments", {
      "put": args({ "path": Json(big_source) }),
    }),
  )
  let big = dir + "/big-got.bin"
  let stopped = call(server, "trac_attachments", {
    "get": args({ "filename": "big.bin", "path": Json(big), "max_size": 1 }),
  })
  assert_true(
    stopped.is_error &&
    stopped.payload
    .stringify()
    .contains("exceeds the max_size limit of 1 bytes"),
    msg=stopped.payload.stringify(),
  )
  assert_false(@fs.exists(big), msg="a stopped get left \{big} behind")
  guard succeed(server, "trac_attachments", { "list": args({}) }) is Array(rows) else {
    fail("list did not answer an array")
  }
  for filename in ["a.bin", "a.2.bin"] {
    assert_true(
      rows.any(row => row is { "filename": String(f), .. } && f == filename),
      msg="\{filename} is not listed",
    )
  }
  assert_false(
    rows.any(row => row is { "filename": "tiny.bin", .. }),
    msg="a refused put was attached",
  )
  ignore(
    succeed(server, "trac_attachments", {
      "delete": args({ "filename": "a.2.bin" }),
    }),
  )
  let gone = call(server, "trac_attachments", {
    "get": args({ "filename": "a.2.bin", "path": Json(dir + "/gone.bin") }),
  })
  guard gone is { is_error: true, payload: { "status": Number(404, ..), .. }, } else {
    fail("the deleted attachment still answered \{gone.payload.stringify()}")
  }
}

///|
async test "trac_attachments round-trips a non-UTF-8 byte on a ticket" {
  let server = full()
  guard succeed(server, "trac_tickets", {
      "create": {
        "summary": Json(@livetest.unique("attachment ticket ")),
        "description": "",
      },
    })
    is { "id": Number(id, ..), .. } else {
    fail("create did not answer an id")
  }
  let id = id.to_int()
  defer @livetest.cleanup(() => {
    ignore(succeed(server, "trac_tickets", { "delete": { "id": Json(id) } }))
  })
  round_trip(server, { "ticket": Json(id) })
}

///|
async test "trac_attachments round-trips a non-UTF-8 byte on a wiki page" {
  let server = full()
  let name = @livetest.unique("Shirousagi/McpAttached")
  ignore(
    succeed(server, "trac_wiki", {
      "put": { "name": Json(name), "text": "attached\n" },
    }),
  )
  defer @livetest.cleanup(() => {
    ignore(succeed(server, "trac_wiki", { "delete": { "name": Json(name) } }))
  })
  round_trip(server, { "page": Json(name) })
}

///|
async test "trac_attachments refuses a missing local file before reaching Trac" {
  let missing = "/nonexistent-\{@livetest.unique("shirousagi-")}/a.bin"
  let called = call(full(), "trac_attachments", {
    "put": { "ticket": 1, "path": Json(missing) },
  })
  guard called is { is_error: true, payload: { "status": Number(0, ..), .. }, } else {
    fail("a missing file answered \{called.payload.stringify()}")
  }
  assert_true(
    called.payload.stringify().contains(missing),
    msg=called.payload.stringify(),
  )
}
