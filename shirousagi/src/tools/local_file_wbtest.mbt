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
  let written = LocalFile::new().save(dir + "/a.bin", file => {
    file.write(b"\xff\x00")
  })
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
    ignore(LocalFile::new().save(path, file => file.write(b"new")))
  })
  assert_true(message.has_prefix("\{path}: "), msg=message)
  assert_true(message.contains("File exists"), msg=message)
  assert_eq(@fs.read_file(path).text(), "kept")
}

///|
async test "LocalFile open answers the size and the content of a file" {
  let dir = scratch_dir("open")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/a.bin"
  @fs.write_file(path, b"\xff\x00\x01")
  let content = LocalFile::new().open(path)
  defer (content.close)()
  assert_eq(content.size, 3L)
  assert_eq(content.reader.read_all().binary(), b"\xff\x00\x01")
}

///|
async test "LocalFile open refuses what is not a regular file" {
  let dir = scratch_dir("open-dir")
  defer @fs.rmdir(dir, recursive=true)
  let message = file_error_message(() => ignore(LocalFile::new().open(dir)))
  assert_eq(message, "\{dir} is not a regular file")
}

///|
async test "LocalFile open refuses a missing file" {
  let dir = scratch_dir("open-missing")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/missing.bin"
  let message = file_error_message(() => ignore(LocalFile::new().open(path)))
  assert_true(message.has_prefix("\{path}: "), msg=message)
  assert_true(message.contains("No such file or directory"), msg=message)
}

///|
async test "LocalFile save removes the partial file when fill fails" {
  let dir = scratch_dir("save-failed")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/partial.bin"
  try
    LocalFile::new().save(path, file => {
      file.write(b"\xff\x00")
      fail("the download broke")
    })
  catch {
    Failure(message) => assert_true(message.contains("the download broke"))
    error => fail("\{error}")
  } noraise {
    _ => fail("a failed fill was saved")
  }
  assert_false(@fs.exists(path), msg="\{path} was left behind")
}

///|
async test "LocalFile save removes the partial file when it is cancelled" {
  let dir = scratch_dir("save-cancelled")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/partial.bin"
  let saved = @async.with_timeout_opt(50, () => {
    LocalFile::new().save(path, file => {
      file.write(b"\xff\x00")
      @async.sleep(60_000)
    })
  })
  assert_true(saved is None, msg="the save outlived its timeout")
  assert_false(@fs.exists(path), msg="\{path} was left behind")
}
