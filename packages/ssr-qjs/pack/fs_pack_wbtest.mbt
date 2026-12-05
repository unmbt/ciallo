///|
test "fs_pack helpers: Windows drive root parent_dir_of and case-insensitive should_skip_entry" {
  assert_eq(parent_dir_of("C:/out.mbt"), None)
  assert_eq(parent_dir_of("C:\\out.mbt"), None)
  assert_eq(parent_dir_of("/out.mbt"), None)
  assert_eq(parent_dir_of("out.mbt"), None)
  assert_eq(parent_dir_of("C:/foo/out.mbt"), Some("C:/foo"))
  assert_eq(parent_dir_of("gen/sub/out.mbt"), Some("gen/sub"))

  assert_true(should_skip_entry(".env"))
  assert_true(should_skip_entry(".ENV"))
  assert_true(should_skip_entry(".ENV.PROD"))
  assert_true(should_skip_entry(".GIT"))
  assert_true(should_skip_entry(".DS_Store"))
  assert_true(should_skip_entry("THUMBS.DB"))
  assert_false(should_skip_entry(".well-known"))
  assert_false(should_skip_entry("security.txt"))
}
