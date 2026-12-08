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
async fn save_new(path : String, content : Bytes) -> String {
  let file = @fs.create(path, allow_existing=false)
  // Registered only once `create` has succeeded, so a refusal to replace an
  // existing file never removes that file.
  let mut complete = false
  defer (if !complete { discard(file, path) })
  file.write(content)
  complete = true
  file.close()
  @fs.realpath(path)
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
async fn load_regular(path : String, max_size : Int64) -> Bytes {
  let kind = @fs.kind(path)
  guard kind == Regular else {
    raise FileError(message="\{path} is not a regular file")
  }
  let file = @fs.open(path, mode=ReadOnly)
  defer file.close()
  let size = file.size()
  if size > max_size {
    raise too_large(path, max_size)
  }
  read_bounded(file, path, max_size)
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
pub impl FilePort for LocalFile with fn save(_, path, content) {
  naming_os_errors(path, () => save_new(path, content))
}

///|
pub impl FilePort for LocalFile with fn load(_, path, max_size) {
  naming_os_errors(path, () => load_regular(path, max_size))
}

///|
pub extend LocalFile with FilePort::{save, load}
