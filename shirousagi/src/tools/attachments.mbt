///|
priv enum AttachmentAction {
  List(@attachments.Target)
  Get(@attachments.Target, String, path~ : String, max_size~ : Int64)
  Put(
    @attachments.Target,
    path~ : String,
    filename~ : String?,
    description~ : String?,
    replace~ : Bool?,
    max_size~ : Int64
  )
  Delete(@attachments.Target, String)
}

///|
const DEFAULT_MAX_SIZE : Int64 = 52428800L

///|
/// A byte count whose JSON is a number.
/// A bare `Int64` would not do for a default, because core encodes `Int64` as
/// a JSON string and the schema would advertise `"52428800"`.
priv struct ByteSize(Int64)

///|
impl ToJson for ByteSize with fn to_json(self) {
  Json::number(self.0.to_double())
}

///|
/// An action on the attachments of exactly one ticket or wiki page.
/// The owner is two flat members rather than one nested object, so a model
/// names it the way the other tools name a ticket or a page.
fn on_target(
  members : Array[@schema.Member],
  build : (@schema.Values, @attachments.Target) -> AttachmentAction raise @schema.SchemaError,
) -> @schema.Schema[AttachmentAction] {
  let ticket = @schema.optional("ticket", ticket_id())
  let page = @schema.optional("page", page_name())
  @schema.record([ticket.as_member(), page.as_member(), ..members], v => {
    let target : @attachments.Target = match (v.get(ticket), v.get(page)) {
      (Some(id), None) => Ticket(id)
      (None, Some(name)) => Wiki(name)
      // require_one has already refused these before the record decodes.
      _ =>
        raise @schema.Invalid(
          path=[],
          message="pass exactly one of `ticket` and `page`",
        )
    }
    build(v, target)
  }).require_one([ticket.as_member(), page.as_member()])
}

///|
fn attachments_input(mode : Mode) -> @schema.Schema[AttachmentAction] {
  let filename = @schema.required(
    "filename",
    @schema.not_blank().describe("Attachment filename, as `list` answers it."),
  )
  let get_path = @schema.required(
    "path",
    @schema.not_blank().describe(
      "Local file to create with the attachment's content. An absolute path is recommended, because a relative one resolves against the working directory of the server process. The file must not already exist.",
    ),
  )
  let max_size = @schema.optional_or(
    "max_size",
    @schema.integer64(min=1)
    .map(n => ByteSize(n))
    .describe(
      "Largest content in bytes the call accepts, \{DEFAULT_MAX_SIZE} (50 MiB) by default.",
    ),
    ByteSize(DEFAULT_MAX_SIZE),
  )
  let put_path = @schema.required(
    "path",
    @schema.not_blank().describe(
      "Local file to attach. An absolute path is recommended, because a relative one resolves against the working directory of the server process.",
    ),
  )
  let put_filename = @schema.optional(
    "filename",
    @schema.not_blank().describe(
      "Name to store the attachment under; the last segment of `path` by default.",
    ),
  )
  let description = @schema.optional(
    "description",
    @schema.string().describe("Description shown next to the attachment."),
  )
  let replace = @schema.optional(
    "replace",
    @schema.boolean().describe(
      "Whether to overwrite an attachment of the same name; when `false` (the default), Trac keeps it and stores the new file under a numbered name such as `a.2.bin`.",
    ),
  )
  let read = [
    ("list", on_target([], (_, target) => AttachmentAction::List(target))),
    (
      "get",
      on_target(
        [filename.as_member(), get_path.as_member(), max_size.as_member()],
        (v, target) => {
          AttachmentAction::Get(
            target,
            v.get(filename),
            path=v.get(get_path),
            max_size=v.get(max_size).0,
          )
        },
      ),
    ),
  ]
  let write = [
    (
      "put",
      on_target(
        [
          put_path.as_member(),
          put_filename.as_member(),
          description.as_member(),
          replace.as_member(),
          max_size.as_member(),
        ],
        (v, target) => {
          AttachmentAction::Put(
            target,
            path=v.get(put_path),
            filename=v.get(put_filename),
            description=v.get(description),
            replace=v.get(replace),
            max_size=v.get(max_size).0,
          )
        },
      ),
    ),
    (
      "delete",
      on_target([filename.as_member()], (v, target) => {
        AttachmentAction::Delete(target, v.get(filename))
      }),
    ),
  ]
  actions(mode, read~, write~)
}

///|
fn attachments_description(mode : Mode) -> String {
  let reading = [
    "Every action names the owner with exactly one of `ticket`, a ticket number, and `page`, a wiki page name.",
    "`list` answers a ticket's attachments as `{filename, description, size, time, author}`, but a wiki page's as `{filename}` only, because Trac reports the size and the rest for ticket attachments alone.",
    "`get` saves an attachment to `path`, a local file it creates and never overwrites, and answers `{path, filename, size}` with the absolute path written. Pass an absolute `path`, because a relative one resolves against the working directory of the server process.",
    "The content is held in memory in full, so `max_size` bounds it, 50 MiB by default. `get` stops a download that grows past the limit and writes nothing.",
  ]
  let lines = match mode {
    Readonly => reading
    Full =>
      [
        ..reading, "`put` attaches the local file at `path` under `filename`, the last segment of `path` by default, and answers the `filename` Trac stored it under, which differs from the one given when an attachment of that name exists and `replace` is not set. Pass an absolute `path` here too.",
        "`put` checks `max_size` against the file before reading it, and sends nothing when the file is larger.",
      ]
  }
  describe_crud_tool(
    "attachments",
    mode,
    full_verbs="List, read, attach, and delete",
    lines~,
  )
}

///|
/// Checks the size before creating the file, so a refusal leaves nothing
/// behind on disk.
/// The length is checked here as well as by the port, so a port that answers
/// more than it was allowed still cannot make the tool write it.
async fn save_attachment(
  port : &AttachmentPort,
  files : &FilePort,
  target : @attachments.Target,
  filename : String,
  path~ : String,
  max_size~ : Int64,
) -> @mcp.ToolResult {
  let content = port.get_attachment(target, filename, max_size) catch {
    TooLarge(..) =>
      return local_failure([
        "attachment \{filename} exceeds the max_size limit of \{max_size} bytes; nothing was written to \{path}",
      ])
    error => return failure_of(error)
  }
  let size = content.length().to_int64()
  if size > max_size {
    return local_failure([
      "attachment \{filename} is \{size} bytes, which exceeds the max_size limit of \{max_size} bytes; nothing was written to \{path}",
    ])
  }
  let written = files.save(path, file => file.write(content)) catch {
    FileError(message~) => return local_failure([message])
    error => raise error
  }
  success({
    "path": Json(written),
    "filename": Json(filename),
    "size": Json(ByteSize(size)),
  })
}

///|
/// The last segment of a path written with `/` or `\`, since the model may
/// name a file of either kind of system.
fn last_segment(path : String) -> String {
  let slash = path.rev_find("/").unwrap_or(-1)
  let backslash = path.rev_find("\\").unwrap_or(-1)
  path[slash.max(backslash) + 1:].to_owned()
}

///|
/// The failure payload of an exchange that streams a local file, which fails
/// either as the file or as Trac.
/// Anything else, a bug above all, is raised rather than shown to the model.
fn streamed_failure(error : Error) -> @mcp.ToolResult raise {
  match error {
    FileError(message~) => local_failure([message])
    @trac.Fault(..) as e => failure_of(e)
    @trac.Http(..) as e => failure_of(e)
    @trac.Decode(..) as e => failure_of(e)
    @trac.Transport(..) as e => failure_of(e)
    @trac.InvalidArgument(..) as e => failure_of(e)
    @trac.TooLarge(..) as e => failure_of(e)
    _ => raise error
  }
}

///|
/// Checks the size before calling Trac, so a local refusal sends nothing.
async fn attach_file(
  port : &AttachmentPort,
  files : &FilePort,
  target : @attachments.Target,
  path~ : String,
  filename~ : String?,
  description~ : String?,
  replace~ : Bool?,
  max_size~ : Int64,
) -> @mcp.ToolResult {
  let content = files.open(path) catch {
    error => return streamed_failure(error)
  }
  defer (content.close)()
  if content.size > max_size {
    return local_failure([
      "\{path} exceeds the max_size limit of \{max_size} bytes",
    ])
  }
  let name = filename.unwrap_or_else(() => last_segment(path))
  let stored = port.put_attachment(
    target,
    name,
    content.reader,
    content.size,
    description?,
    replace?,
  ) catch {
    error => return streamed_failure(error)
  }
  success({ "filename": Json(stored), "size": Json(ByteSize(content.size)) })
}

///|
/// `trac_attachments`: the files attached to tickets and wiki pages.
/// `Readonly` mode leaves out put and delete; `get` stays, because it writes
/// only to the caller's own filesystem.
pub fn attachments_tool(
  port : &AttachmentPort,
  files : &FilePort,
  mode : Mode,
) -> @mcp.Tool {
  @mcp.tool(
    name="trac_attachments",
    description=attachments_description(mode),
    input=attachments_input(mode),
    handler=async fn(action) {
      match action {
        List(target) => respond(() => port.attachments(target))
        Get(target, filename, path~, max_size~) =>
          save_attachment(port, files, target, filename, path~, max_size~)
        Put(target, path~, filename~, description~, replace~, max_size~) =>
          attach_file(
            port,
            files,
            target,
            path~,
            filename~,
            description~,
            replace~,
            max_size~,
          )
        Delete(target, filename) =>
          respond_ok(() => port.delete_attachment(target, filename))
      }
    },
  )
}
