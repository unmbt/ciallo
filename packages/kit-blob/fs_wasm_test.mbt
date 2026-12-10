///|
async test "FsBlobStore wasm explicitly fails closed with StorageFailure" {
  let store : &@blob.BlobStore = @blob.FsBlobStore::FsBlobStore(root_dir="/tmp")
  let put_err = try {
    store.put(key="a.txt", content_type="text/plain", data=b"hi")
    false
  } catch {
    @blob.BlobError::StorageFailure(_) => true
    _ => false
  }
  assert_true(put_err)
  let get_err = try {
    ignore(store.get(key="a.txt"))
    false
  } catch {
    @blob.BlobError::StorageFailure(_) => true
    _ => false
  }
  assert_true(get_err)
  let del_err = try {
    store.delete(key="a.txt")
    false
  } catch {
    @blob.BlobError::StorageFailure(_) => true
    _ => false
  }
  assert_true(del_err)
}
