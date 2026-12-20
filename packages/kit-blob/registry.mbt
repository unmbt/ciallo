///|
/// Strongly-typed DI / per-request `Env` context key for `BlobRegistry`.
pub let blob_registry_key : @runtime.ContextKey[BlobRegistry] = @runtime.ContextKey::ContextKey(
  "ciallo.blob.registry",
  missing_status=503,
  missing_detail="BlobRegistry is not configured",
)

///|
/// Named multi-instance `BlobStore` registry supporting runtime default-instance switching
/// while preserving direct read/delete resolution by historical `instance_id`.
pub struct BlobRegistry {
  priv instances : Map[String, &BlobStore]
  priv order : Array[String]
  priv mut default_id : String?
}

///|
pub fn BlobRegistry::BlobRegistry() -> BlobRegistry {
  { instances: Map([]), order: [], default_id: None, }
}

///|
/// Registers or replaces a named `&BlobStore` instance.
/// Sets it as the default instance if `is_default=true` or if no default exists yet.
pub fn BlobRegistry::register(
  self : BlobRegistry,
  instance_id~ : String,
  store : &BlobStore,
  is_default~ : Bool = false,
) -> BlobRegistry {
  let id = instance_id.trim().to_owned()
  if !self.instances.contains(id) {
    self.order.push(id)
  }
  self.instances[id] = store
  if is_default || self.default_id is None {
    self.default_id = Some(id)
  }
  self
}

///|
/// Removes a named instance. If it was the current default, clears the default instance.
/// Returns `true` if the instance existed.
pub fn BlobRegistry::unregister(
  self : BlobRegistry,
  instance_id : StringView,
) -> Bool {
  let id = instance_id.trim().to_owned()
  if !self.instances.contains(id) {
    return false
  }
  self.instances.remove(id)
  let mut idx = -1
  for i in 0..<self.order.length() {
    if self.order[i] == id {
      idx = i
      break
    }
  }
  if idx >= 0 {
    ignore(self.order.remove(idx))
  }
  match self.default_id {
    Some(cur) if cur == id => self.default_id = None
    _ => ()
  }
  true
}

///|
/// Switches the default storage instance used for new uploads without invalidating
/// previously registered instances referenced by historical records.
pub fn BlobRegistry::set_default(
  self : BlobRegistry,
  instance_id : StringView,
) -> Unit raise BlobError {
  let id = instance_id.trim().to_owned()
  if !self.instances.contains(id) {
    raise BlobError::StorageFailure("unknown blob storage instance: \{id}")
  }
  self.default_id = Some(id)
}

///|
pub fn BlobRegistry::default_instance_id(self : BlobRegistry) -> String? {
  self.default_id
}

///|
pub fn BlobRegistry::get_instance(
  self : BlobRegistry,
  instance_id : StringView,
) -> &BlobStore? {
  self.instances.get(instance_id.trim().to_owned())
}

///|
pub fn BlobRegistry::require_instance(
  self : BlobRegistry,
  instance_id : StringView,
) -> &BlobStore raise BlobError {
  let id = instance_id.trim().to_owned()
  match self.instances.get(id) {
    Some(store) => store
    None =>
      raise BlobError::StorageFailure("unknown blob storage instance: \{id}")
  }
}

///|
pub fn BlobRegistry::default_store(self : BlobRegistry) -> &BlobStore? {
  match self.default_id {
    Some(id) => self.instances.get(id)
    None => None
  }
}

///|
pub fn BlobRegistry::require_default(
  self : BlobRegistry,
) -> &BlobStore raise BlobError {
  match self.default_id {
    Some(id) => self.require_instance(id)
    None => raise BlobError::StorageFailure("no default blob storage instance")
  }
}

///|
/// Resolves `instance_id` if provided (and non-empty), otherwise falls back to the default instance.
pub fn BlobRegistry::resolve(
  self : BlobRegistry,
  instance_id? : String,
) -> &BlobStore raise BlobError {
  match instance_id {
    Some(id) if !id.trim().is_empty() => self.require_instance(id)
    _ => self.require_default()
  }
}

///|
pub fn BlobRegistry::list_instances(self : BlobRegistry) -> Array[String] {
  self.order.copy()
}

///|
pub fn BlobRegistry::len(self : BlobRegistry) -> Int32 {
  self.instances.length()
}

///|
pub impl BlobStore for BlobRegistry with fn put(
  self,
  key~ : String,
  content_type~ : String,
  data~ : Bytes,
) -> Unit raise BlobError {
  self.require_default().put(key~, content_type~, data~)
}

///|
pub impl BlobStore for BlobRegistry with fn get(self, key~ : String) -> BlobObject? raise BlobError {
  self.require_default().get(key~)
}

///|
pub impl BlobStore for BlobRegistry with fn delete(self, key~ : String) -> Unit raise BlobError {
  self.require_default().delete(key~)
}

///|
pub impl BlobStore for BlobRegistry with fn head(self, key~ : String) -> BlobMeta? raise BlobError {
  self.require_default().head(key~)
}

///|
pub impl BlobStore for BlobRegistry with fn put_stream(
  self,
  key~ : String,
  content_type~ : String,
  content_length? : Int64,
  stream~ : @http.ByteStream,
) -> BlobMeta raise BlobError {
  self
  .require_default()
  .put_stream(key~, content_type~, content_length?, stream~)
}

///|
pub impl BlobStore for BlobRegistry with fn get_stream(
  self,
  key~ : String,
  range? : @http.ByteRange,
) -> (BlobMeta, @http.ByteStream)? raise BlobError {
  self.require_default().get_stream(key~, range?)
}

///|
pub extend BlobRegistry with BlobStore::{
  put,
  get,
  delete,
  head,
  put_stream,
  get_stream,
}
