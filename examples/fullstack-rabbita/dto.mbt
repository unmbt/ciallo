///|
#ciallo.schema
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct ArticleDto {
  id : Int32
  title : String
  summary : String
}

///|
#ciallo.schema
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct CreateArticleReq {
  /// #ciallo.string(min_len=1, max_len=120)
  title : String
  /// #ciallo.string(min_len=1, max_len=400)
  summary : String
}

///|
#ciallo.schema
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct ArticleListResp {
  items : Array[ArticleDto]
}
