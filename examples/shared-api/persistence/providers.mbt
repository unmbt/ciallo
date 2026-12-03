///|
pub struct TodoConfig {
  table_prefix : String
}

///|
pub struct TodoRepository {
  config : TodoConfig
}

///|
pub struct TodoService {
  repo : TodoRepository
}

///|
#ciallo.provider
pub fn provide_todo_config() -> TodoConfig {
  { table_prefix: "ciallo_", }
}

///|
#ciallo.provider
pub fn provide_todo_repository(config : TodoConfig) -> TodoRepository {
  { config, }
}

///|
#ciallo.provider
pub fn provide_todo_service(repo : TodoRepository) -> TodoService {
  { repo, }
}
