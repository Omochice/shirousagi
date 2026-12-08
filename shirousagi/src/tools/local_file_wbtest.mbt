///|
/// Honours `TMPDIR`, which `@fs.tmpdir` ignores outside Android and Windows,
/// so the tests run where the environment allows writing.
async fn scratch_dir(name : String) -> String {
  let base = @env.get_env_var("TMPDIR").unwrap_or("/tmp")
  let dir = "\{base.trim_end(chars="/")}/shirousagi-\{name}-\{@env.now()}"
  @fs.mkdir(dir, permission=0o700)
  dir
}

///|
async fn file_error_message(call : async () -> Unit) -> String noraise {
  try call() catch {
    FileError(message~) => message
    other => "unexpected \{other}"
  } noraise {
    _ => "no FileError"
  }
}

///|
async test "LocalFile save writes a new file and answers its absolute path" {
  let dir = scratch_dir("save-new")
  defer @fs.rmdir(dir, recursive=true)
  let written = LocalFile::new().save(dir + "/a.bin", b"\xff\x00")
  assert_eq(written, @fs.realpath(dir) + "/a.bin")
  assert_eq(@fs.read_file(written).binary(), b"\xff\x00")
}

///|
async test "LocalFile save never replaces an existing file" {
  let dir = scratch_dir("save-existing")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/kept.txt"
  @fs.write_file(path, "kept")
  let message = file_error_message(() => {
    ignore(LocalFile::new().save(path, b"new"))
  })
  assert_true(message.has_prefix("\{path}: "), msg=message)
  assert_true(message.contains("File exists"), msg=message)
  assert_eq(@fs.read_file(path).text(), "kept")
}

///|
async test "LocalFile load answers the content of a file within max_size" {
  let dir = scratch_dir("load-within")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/a.bin"
  @fs.write_file(path, b"\xff\x00\x01")
  assert_eq(LocalFile::new().load(path, 3L), b"\xff\x00\x01")
}

///|
async test "LocalFile load refuses a file larger than max_size" {
  let dir = scratch_dir("load-over")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/a.bin"
  @fs.write_file(path, b"\xff\x00\x01")
  let message = file_error_message(() => ignore(LocalFile::new().load(path, 2L)))
  assert_eq(message, "\{path} exceeds the max_size limit of 2 bytes")
}

///|
async test "LocalFile load refuses what is not a regular file" {
  let dir = scratch_dir("load-dir")
  defer @fs.rmdir(dir, recursive=true)
  let message = file_error_message(() => ignore(LocalFile::new().load(dir, 10L)))
  assert_eq(message, "\{dir} is not a regular file")
}

///|
async test "LocalFile load refuses a missing file" {
  let dir = scratch_dir("load-missing")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/missing.bin"
  let message = file_error_message(() => {
    ignore(LocalFile::new().load(path, 10L))
  })
  assert_true(message.has_prefix("\{path}: "), msg=message)
  assert_true(message.contains("No such file or directory"), msg=message)
}

///|
async test "read_bounded stops at max_size even when the stream outgrows the size seen before reading" {
  let reader = @io.MemoryReader(w => w.write(b"abc"))
  let message = file_error_message(() => {
    ignore(read_bounded(reader, "grown.txt", 2L))
  })
  assert_eq(message, "grown.txt exceeds the max_size limit of 2 bytes")
  let exact = @io.MemoryReader(w => w.write(b"abc"))
  assert_eq(read_bounded(exact, "exact.txt", 3L), b"abc")
}
