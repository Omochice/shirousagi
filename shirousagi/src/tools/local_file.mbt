///|
/// The filesystem of the server process.
pub struct LocalFile {}

///|
/// The filesystem the registry hands to `trac_attachments`.
pub fn LocalFile::new() -> LocalFile {
  LocalFile::{ }
}

///|
/// Shows the whole `OSError` rather than its bare reason, because the async
/// library keeps `errno_to_string` for internal use.
fn os_failure(path : String, error : @os_error.OSError) -> FileError {
  FileError(message="\{path}: \{error}")
}

///|
fn too_large(path : String, max_size : Int64) -> FileError {
  FileError(message="\{path} exceeds the max_size limit of \{max_size} bytes")
}

///|
/// Runs from a `defer` because cancellation is a signal that `catch` cannot see.
/// Best-effort, so a failed removal cannot hide the error that explains why the
/// write stopped.
async fn discard(file : @fs.File, path : String) -> Unit noraise + nocancel {
  file.close()
  @fs.remove(path) catch {
    _ => ()
  }
}

///|
async fn save_new(path : String, fill : async (&@io.Writer) -> Unit) -> String {
  let file = @fs.create(path, allow_existing=false)
  // Registered only once `create` has succeeded, so a refusal to replace an
  // existing file never removes that file.
  let mut complete = false
  defer (if !complete { discard(file, path) })
  fill(file)
  file.close()
  let saved = @fs.realpath(path)
  // Set only after `realpath`, so a save reported as failed leaves no file to
  // block the retry.
  complete = true
  saved
}

///|
/// Counts the bytes as they arrive because the file can grow after its size
/// was checked.
async fn read_bounded(
  reader : &@io.Reader,
  path : String,
  max_size : Int64,
) -> Bytes {
  let buffer = Buffer()
  let mut read = 0L
  while reader.read_some() is Some(chunk) {
    read += chunk.length().to_int64()
    if read > max_size {
      raise too_large(path, max_size)
    }
    buffer.write_bytes(chunk)
  }
  buffer.to_bytes()
}

///|
/// A file being read, whose read failures name the file as the open did.
priv struct NamedReader {
  file : @fs.File
  path : String
}

///|
impl @io.Reader for NamedReader with fn _get_internal_buffer(self) {
  @io.Reader::_get_internal_buffer(self.file)
}

///|
impl @io.Reader for NamedReader with fn _direct_read(
  self,
  buf,
  offset~,
  max_len~,
) {
  naming_os_errors(self.path, () => {
    @io.Reader::_direct_read(self.file, buf, offset~, max_len~)
  })
}

///|
async fn open_regular(path : String) -> LocalContent {
  let kind = @fs.kind(path)
  guard kind == Regular else {
    raise FileError(message="\{path} is not a regular file")
  }
  let file = @fs.open(path, mode=ReadOnly)
  let size = {
    errdefer file.close()
    file.size()
  }
  { size, reader: NamedReader::{ file, path, }, close: () => file.close(), }
}

///|
/// Leaves every other error as it is, cancellation above all, so that only a
/// filesystem refusal becomes the failure shown to the model.
async fn[T] naming_os_errors(path : String, op : async () -> T) -> T {
  op() catch {
    @os_error.OSError(_) as error => raise os_failure(path, error)
    error => raise error
  }
}

///|
pub impl FilePort for LocalFile with fn save(_, path, fill) {
  naming_os_errors(path, () => save_new(path, fill))
}

///|
pub impl FilePort for LocalFile with fn open(_, path) {
  naming_os_errors(path, () => open_regular(path))
}

///|
pub extend LocalFile with FilePort::{save, open}
