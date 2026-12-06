///|
#ciallo.schema
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct ProjectRecord {
  id : Int64
  name : String
  owner : String
  /// #ciallo.sensitive
  internal_audit_token : String
}

///|
#ciallo.schema
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct ProjectListResp {
  projects : Array[ProjectRecord]
}

///|
#ciallo.schema
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct CreateProjectReq {
  /// #ciallo.string(min_len=1, max_len=120)
  name : String
  /// #ciallo.string(min_len=1, max_len=80)
  owner : String
}

///|
#ciallo.schema
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct SessionLoginResp {
  authenticated : Bool
  session_id : String
}
