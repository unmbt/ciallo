///|
#ciallo.schema
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct DemoPost {
  id : Int32
  slug : String
  title : String
}

///|
#ciallo.schema
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct PostListResp {
  posts : Array[DemoPost]
}

///|
#ciallo.schema
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct SlowPostListResp {
  posts : Array[DemoPost]
  delay_ms : Int32
}

///|
#ciallo.schema
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct SlowPostsQuery {
  /// #ciallo.int(min=0, max=3000)
  delay : Int32?
}

///|
#ciallo.schema
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct CreatePostReq {
  /// #ciallo.string(min_len=1, max_len=200)
  title : String
}

///|
#ciallo.schema
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct CreatePostResp {
  post : DemoPost
  total_posts : Int32
}

///|
#ciallo.schema
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct SiteStatsResp {
  total_posts : Int32
  runtime : String
}

///|
#ciallo.schema
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct SessionStatusResp {
  authenticated : Bool
}
