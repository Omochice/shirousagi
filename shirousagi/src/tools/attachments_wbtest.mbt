///|
struct FakeAttachments {
  calls : Array[String]
  failure : @trac.TracError?
}

///|
fn FakeAttachments::new(failure? : @trac.TracError) -> FakeAttachments {
  { calls: [], failure, }
}

///|
fn FakeAttachments::record(
  self : FakeAttachments,
  call : String,
) -> Unit raise @trac.TracError {
  self.calls.push(call)
  if self.failure is Some(error) {
    raise error
  }
}

///|
fn target_label(target : @attachments.Target) -> String {
  match target {
    Ticket(id) => "ticket:\{id}"
    Wiki(page) => "wiki:\{page}"
  }
}

///|
impl AttachmentPort for FakeAttachments with fn attachments(self, target) {
  self.record("list \{target_label(target)}")
  [{ "filename": "a.bin" }]
}

///|
impl AttachmentPort for FakeAttachments with fn get_attachment(
  self,
  target,
  filename,
  sink,
  max_size,
) {
  self.record("get \{target_label(target)} \{filename} max_size=\{max_size}")
  sink.write(b"\xff")
  sink.write(b"\x00")
  { size: 2L, streamed: true, }
}

///|
impl AttachmentPort for FakeAttachments with fn put_attachment(
  self,
  target,
  filename,
  content,
  size,
  description?,
  replace?,
) {
  let description = description.unwrap_or("-")
  let replace = match replace {
    Some(true) => "true"
    Some(false) => "false"
    None => "-"
  }
  let bytes = content.read_all().binary()
  self.record(
    "put \{target_label(target)} \{filename} \{bytes} size=\{size} description=\{description} replace=\{replace}",
  )
  "a.2.bin"
}

///|
impl AttachmentPort for FakeAttachments with fn delete_attachment(
  self,
  target,
  filename,
) {
  self.record("delete \{target_label(target)} \{filename}")
}

///|
/// Collects what is written to it, standing in for a file on disk.
struct Collector {
  buffer : Buffer
  failure : String?
}

///|
impl @io.Writer for Collector with fn write_once(self, buf, offset~, len~) {
  if self.failure is Some(message) && !self.buffer.is_empty() {
    raise FileError(message~)
  }
  self.buffer.write_bytesview(buf[offset:offset + len])
  len
}

///|
struct FakeFiles {
  saved : Array[(String, Bytes)]
  discarded : Array[String]
  opened : Array[String]
  mut closed : Int32
  save_failure : String?
  write_failure : String?
  missing : Bool
  unreadable : Bool
  content : Bytes
}

///|
fn FakeFiles::new(
  save_failure? : String,
  write_failure? : String,
  missing~ : Bool = false,
  unreadable~ : Bool = false,
) -> FakeFiles {
  {
    saved: [],
    discarded: [],
    opened: [],
    closed: 0,
    save_failure,
    write_failure,
    missing,
    unreadable,
    content: b"\xe3\x81\x82",
  }
}

///|
impl FilePort for FakeFiles with fn save(self, path, fill) {
  if self.save_failure is Some(message) {
    raise FileError(message~)
  }
  let file = Collector::{ buffer: Buffer(), failure: self.write_failure, }
  {
    errdefer self.discarded.push(path)
    fill(file)
  }
  self.saved.push((path, file.buffer.to_bytes()))
  "/abs/" + path
}

///|
impl FilePort for FakeFiles with fn open(self, path) {
  self.opened.push(path)
  if self.missing {
    raise FileError(message="\{path}: No such file or directory")
  }
  let content = self.content
  let unreadable = self.unreadable
  let reader = @io.MemoryReader(w => {
    w.write(content[:1])
    if unreadable {
      raise FileError(message="\{path}: Input/output error")
    }
    w.write(content[1:])
  })
  {
    size: content.length().to_int64(),
    reader,
    close: () => {
      self.closed += 1
      reader.close()
    },
  }
}

///|
fn attachments_tools(
  fake : FakeAttachments,
  files~ : FakeFiles = FakeFiles::new(),
  mode~ : Mode = Full,
) -> Array[@mcp.Tool] {
  [attachments_tool(fake, files, mode)]
}

///|
async test "list names the ticket or the page" {
  let fake = FakeAttachments::new()
  let tools = attachments_tools(fake)
  let listed = call_tool(tools, "trac_attachments", { "list": { "ticket": 3 } })
  assert_eq(listed.text, "[{\"filename\":\"a.bin\"}]")
  assert_eq(fake.calls, ["list ticket:3"])
}

///|
async test "get saves the content to path and answers where it went" {
  let fake = FakeAttachments::new()
  let files = FakeFiles::new()
  let got = call_tool(attachments_tools(fake, files~), "trac_attachments", {
    "get": { "page": "Guide/Install", "filename": "a.bin", "path": "out.bin" },
  })
  assert_eq(got.is_error, false)
  assert_eq(
    got.text,
    "{\"path\":\"/abs/out.bin\",\"filename\":\"a.bin\",\"size\":2}",
  )
  assert_eq(fake.calls, ["get wiki:Guide/Install a.bin max_size=52428800"])
  assert_eq(files.saved, [("out.bin", b"\xff\x00")])
}

///|
async test "get passes max_size on and writes content exactly that long" {
  let fake = FakeAttachments::new()
  let files = FakeFiles::new()
  let got = call_tool(attachments_tools(fake, files~), "trac_attachments", {
    "get": {
      "ticket": 3,
      "filename": "a.bin",
      "path": "out.bin",
      "max_size": 2,
    },
  })
  assert_eq(got.is_error, false)
  assert_eq(fake.calls, ["get ticket:3 a.bin max_size=2"])
  assert_eq(files.saved, [("out.bin", b"\xff\x00")])
}

///|
async test "get reports an attachment Trac refused as too large and leaves no file behind" {
  let files = FakeFiles::new()
  let got = call_tool(
    attachments_tools(FakeAttachments::new(failure=TooLarge(limit=1L)), files~),
    "trac_attachments",
    {
      "get": {
        "ticket": 3,
        "filename": "a.bin",
        "path": "out.bin",
        "max_size": 1,
      },
    },
  )
  assert_eq(got.is_error, true)
  assert_eq(
    got.text,
    "{\"status\":0,\"errors\":[\"attachment a.bin exceeds the max_size limit of 1 bytes; nothing was written to out.bin\"]}",
  )
  assert_eq(files.saved, [])
  assert_eq(files.discarded, ["out.bin"])
}

///|
async test "get refuses content the port answered above max_size and leaves no file behind" {
  let files = FakeFiles::new()
  let got = call_tool(
    attachments_tools(FakeAttachments::new(), files~),
    "trac_attachments",
    {
      "get": {
        "ticket": 3,
        "filename": "a.bin",
        "path": "out.bin",
        "max_size": 1,
      },
    },
  )
  assert_eq(got.is_error, true)
  assert_eq(
    got.text,
    "{\"status\":0,\"errors\":[\"attachment a.bin exceeds the max_size limit of 1 bytes; nothing was written to out.bin\"]}",
  )
  assert_eq(files.saved, [])
  assert_eq(files.discarded, ["out.bin"])
}

///|
async test "get refuses an existing path before asking Trac" {
  let fake = FakeAttachments::new()
  let got = call_tool(
    attachments_tools(
      fake,
      files=FakeFiles::new(save_failure="out.bin: File exists"),
    ),
    "trac_attachments",
    { "get": { "ticket": 3, "filename": "a.bin", "path": "out.bin" } },
  )
  assert_eq(got.is_error, true)
  assert_eq(got.text, "{\"status\":0,\"errors\":[\"out.bin: File exists\"]}")
  assert_eq(fake.calls, [])
}

///|
async test "get reports a failure writing the file midway and leaves no file behind" {
  let files = FakeFiles::new(write_failure="out.bin: No space left on device")
  let got = call_tool(
    attachments_tools(FakeAttachments::new(), files~),
    "trac_attachments",
    { "get": { "ticket": 3, "filename": "a.bin", "path": "out.bin" } },
  )
  assert_eq(got.is_error, true)
  assert_eq(
    got.text,
    "{\"status\":0,\"errors\":[\"out.bin: No space left on device\"]}",
  )
  assert_eq(files.saved, [])
  assert_eq(files.discarded, ["out.bin"])
}

///|
async test "get reports a Trac fault met while saving and leaves no file behind" {
  let files = FakeFiles::new()
  let got = call_tool(
    attachments_tools(
      FakeAttachments::new(failure=Fault(code=403, message="no permission")),
      files~,
    ),
    "trac_attachments",
    { "get": { "ticket": 3, "filename": "a.bin", "path": "out.bin" } },
  )
  assert_eq(got.text, "{\"status\":403,\"errors\":[\"no permission\"]}")
  assert_eq(files.discarded, ["out.bin"])
}

///|
async test "put sends the file at path and answers the stored filename" {
  let fake = FakeAttachments::new()
  let files = FakeFiles::new()
  let tools = attachments_tools(fake, files~)
  let called = call_tool(tools, "trac_attachments", {
    "put": {
      "ticket": 3,
      "path": "/work/report.txt",
      "filename": "a.bin",
      "description": "three bytes",
      "replace": true,
    },
  })
  assert_eq(called.is_error, false)
  assert_eq(called.text, "{\"filename\":\"a.2.bin\",\"size\":3}")
  ignore(
    call_tool(tools, "trac_attachments", {
      "put": { "page": "WikiStart", "path": "e", "max_size": 3 },
    }),
  )
  assert_eq(files.opened, ["/work/report.txt", "e"])
  assert_eq(files.closed, 2)
  assert_eq(fake.calls, [
    "put ticket:3 a.bin b\"\\xe3\\x81\\x82\" size=3 description=three bytes replace=true",
    "put wiki:WikiStart e b\"\\xe3\\x81\\x82\" size=3 description=- replace=-",
  ])
}

///|
async test "put names the attachment after the last segment of path by default" {
  let fake = FakeAttachments::new()
  let tools = attachments_tools(fake)
  for
    path in [
      "dir/sub/r.txt", "C:\\dir\\r.txt", "a\\b/r.txt", "a/b\\r.txt", "/資料/報告.txt",
      "/🐇/d\\é.txt",
    ] {
    ignore(
      call_tool(tools, "trac_attachments", {
        "put": { "ticket": 3, "path": Json(path) },
      }),
    )
  }
  assert_eq(
    fake.calls.map(call => call.split(" ").nth(2).unwrap().to_owned()),
    ["r.txt", "r.txt", "r.txt", "r.txt", "報告.txt", "é.txt"],
  )
}

///|
async test "put counts max_size in bytes and refuses a larger file before reaching Trac" {
  let fake = FakeAttachments::new()
  let files = FakeFiles::new()
  let tools = attachments_tools(fake, files~)
  let refused = call_tool(tools, "trac_attachments", {
    "put": { "ticket": 3, "path": "a.txt", "max_size": 2 },
  })
  assert_eq(refused.is_error, true)
  assert_eq(
    refused.text,
    "{\"status\":0,\"errors\":[\"a.txt exceeds the max_size limit of 2 bytes\"]}",
  )
  assert_eq(files.closed, 1)
  assert_eq(fake.calls, [])
  let accepted = call_tool(tools, "trac_attachments", {
    "put": { "ticket": 3, "path": "a.txt", "max_size": 3 },
  })
  assert_eq(accepted.is_error, false)
  assert_eq(fake.calls.length(), 1)
}

///|
async test "put reports a local file failure as a failure payload" {
  let fake = FakeAttachments::new()
  let called = call_tool(
    attachments_tools(fake, files=FakeFiles::new(missing=true)),
    "trac_attachments",
    { "put": { "ticket": 3, "path": "gone.txt" } },
  )
  assert_eq(called.is_error, true)
  assert_eq(
    called.text,
    "{\"status\":0,\"errors\":[\"gone.txt: No such file or directory\"]}",
  )
  assert_eq(fake.calls, [])
}

///|
async test "put reports a failure reading the local file midway as a failure payload" {
  let files = FakeFiles::new(unreadable=true)
  let called = call_tool(
    attachments_tools(FakeAttachments::new(), files~),
    "trac_attachments",
    { "put": { "ticket": 3, "path": "flaky.txt" } },
  )
  assert_eq(called.is_error, true)
  assert_eq(
    called.text,
    "{\"status\":0,\"errors\":[\"flaky.txt: Input/output error\"]}",
  )
  assert_eq(files.closed, 1)
}

///|
async test "attachments: delete answers ok" {
  let fake = FakeAttachments::new()
  let called = call_tool(attachments_tools(fake), "trac_attachments", {
    "delete": { "page": "WikiStart", "filename": "a.bin" },
  })
  assert_eq(called.text, "{\"ok\":true}")
  assert_eq(fake.calls, ["delete wiki:WikiStart a.bin"])
}

///|
async test "attachments: validation reports the exact message for each rule" {
  let fake = FakeAttachments::new()
  let tools = attachments_tools(fake)
  let cases : Array[(Json, String)] = [
    (
      { "list": {} },
      "invalid arguments: list: one of `ticket` and `page` is required",
    ),
    (
      { "list": { "ticket": 3, "page": "WikiStart" } },
      "invalid arguments: list: `ticket` and `page` cannot be given together",
    ),
    (
      { "list": { "ticket": 0 } },
      "invalid arguments: list.ticket: must be at least 1",
    ),
    (
      { "list": { "page": " " } },
      "invalid arguments: list.page: must not be blank",
    ),
    (
      { "get": { "ticket": 3, "filename": "", "path": "out.bin" } },
      "invalid arguments: get.filename: must not be blank",
    ),
    (
      { "get": { "ticket": 3, "filename": "a" } },
      "invalid arguments: get.path: is required",
    ),
    (
      { "get": { "ticket": 3, "filename": "a", "path": " " } },
      "invalid arguments: get.path: must not be blank",
    ),
    (
      { "get": { "ticket": 3, "filename": "a", "path": "o", "max_size": 0 } },
      "invalid arguments: get.max_size: must be at least 1",
    ),
    (
      { "get": { "ticket": 3, "filename": "a", "path": "o", "max_size": "1" } },
      "invalid arguments: get.max_size: expected an integer",
    ),
    (
      { "put": { "ticket": 3, "filename": "a" } },
      "invalid arguments: put.path: is required",
    ),
    (
      { "put": { "ticket": 3, "path": "" } },
      "invalid arguments: put.path: must not be blank",
    ),
    (
      { "put": { "ticket": 3, "path": "a", "filename": " " } },
      "invalid arguments: put.filename: must not be blank",
    ),
    (
      { "put": { "ticket": 3, "path": "a", "max_size": 0 } },
      "invalid arguments: put.max_size: must be at least 1",
    ),
    (
      { "put": { "ticket": 3, "path": "a", "content_base64": "/w==" } },
      "invalid arguments: put.content_base64: unknown field",
    ),
  ]
  for entry in cases {
    let called = call_tool(tools, "trac_attachments", entry.0)
    assert_eq(called.is_error, true)
    assert_true(
      called.text.contains(entry.1),
      msg="\{called.text} lacks \{entry.1}",
    )
  }
  assert_eq(fake.calls, [])
}

///|
async test "attachments: readonly mode keeps list and get only" {
  let fake = FakeAttachments::new()
  let tools = attachments_tools(fake, mode=Readonly)
  for action in ["put", "delete"] {
    let called = call_tool(
      tools,
      "trac_attachments",
      Json::object(
        Map([(action, { "ticket": 3, "filename": "a", "path": "a" })]),
      ),
    )
    assert_eq(
      called.text,
      "{\"status\":0,\"errors\":[\"invalid arguments: unknown action `\{action}`, one of `list` and `get`\"]}",
    )
  }
  assert_eq(fake.calls, [])
  let listed = list_tools(tools)
  guard listed
    is {
      "tools": [
        {
          "description": String(text),
          "inputSchema": { "properties": Object(actions), .. },
          ..
        },
      ],
      ..
    } else {
    fail("no keyed schema in \{listed.stringify()}")
  }
  assert_eq(actions.keys().collect(), ["list", "get"])
  assert_true(text.has_prefix("List and show Trac attachments."))
  assert_false(text.contains("`put`"))
}

///|
async test "attachments: the schema advertises the owner choice" {
  let text = list_tools(attachments_tools(FakeAttachments::new())).stringify()
  assert_true(
    text.contains(
      "\"oneOf\":[{\"required\":[\"ticket\"]},{\"required\":[\"page\"]}]",
    ),
    msg=text,
  )
  assert_false(text.contains("base64"), msg=text)
}

///|
async test "attachments: the max_size default is advertised as a number" {
  let listed = list_tools(attachments_tools(FakeAttachments::new()))
  guard listed
    is {
      "tools": [
        {
          "inputSchema": {
            "properties": {
              "get": { "properties": { "max_size": max_size, .. }, .. },
              "put": { "properties": { "max_size": put_max_size, .. }, .. },
              ..
            },
            ..
          },
          ..
        },
      ],
      ..
    } else {
    fail("no get.max_size and put.max_size in \{listed.stringify()}")
  }
  assert_eq(put_max_size, max_size)
  guard max_size
    is { "default": Number(default, ..), "minimum": Number(1, ..), .. } else {
    fail("unexpected max_size schema \{max_size.stringify()}")
  }
  assert_eq(default, 52428800)
  assert_true(
    max_size.stringify().contains("\"default\":52428800"),
    msg=max_size.stringify(),
  )
}

///|
async test "attachments: a Trac failure becomes a failure payload" {
  let tools = attachments_tools(
    FakeAttachments::new(
      failure=Fault(
        code=404,
        message="Attachment 'ticket:2: nope' does not exist.",
      ),
    ),
  )
  let called = call_tool(tools, "trac_attachments", {
    "get": { "ticket": 2, "filename": "nope", "path": "out.bin" },
  })
  assert_eq(called.is_error, true)
  assert_eq(
    called.text,
    "{\"status\":404,\"errors\":[\"Attachment 'ticket:2: nope' does not exist.\"]}",
  )
}
