///|
#orm.table(name="todos")
#derive(Debug, Eq)
pub(all) struct TodoRow {
  /// #orm.pk(auto_increment=true)
  id : Int64
  /// #orm.col(unique=true)
  slug : String
  title : String
  done : Bool
}

///|
#orm.sql("SELECT id, slug, title, done FROM todos WHERE done = :done ORDER BY id ASC")
#orm.query_fn(name="list_todos_by_done", params="done:Bool", returns="TodoRow")
pub fn todo_row_schema_marker() -> Unit {
  ()
}
