///|
#ciallo.schema
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct PostDto {
  id : Int32
  slug : String
  title : String
}

///|
#ciallo.schema
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct PostListResp {
  posts : Array[PostDto]
}

///|
#ciallo.schema
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct SiteStatsResp {
  total_posts : Int32
  runtime : String
}
