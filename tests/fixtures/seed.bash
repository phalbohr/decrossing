seed_test_task() {
  fl_user 77 dev-a "Dev A"
  fl_user 78 dev-b "Dev B"
  fl_project 101 sandbox/services/user-service
  fl_project 102 sandbox/services/frontend
  fl_project 103 sandbox/services/inventory-service
  fl_project 104 sandbox/umbrella
  fl_project 105 other/landing
  fl_group 10 sandbox/services 101 102 103
  local pid iid
  for pid in 101 102 103; do
    for iid in 1 2 3; do
      fl_issue "$pid" "$iid" 77 "Issue $iid"
    done
  done
  fl_issue 105 1 77 "Landing page"
}
