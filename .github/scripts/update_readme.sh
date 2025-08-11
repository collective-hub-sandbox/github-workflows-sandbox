repo="collective-hub/github-workflows"

get_docs_list() {
  local base="$1"
  find "$base" -type f -name "*.md" | sort | sed "s|$base/||" | sed 's/\.md$//'
}

get_doc_title() {
  local file="$1"
  grep '^## ' $file | sed 's/## //'
}

get_meta() {
  local tag="$1"
  local file="$2"
  local docstring=$(grep -m 1 'action-docs-all' $file)
  local regex="$tag=\"([a-zA-Z0-9./\-]+)\""

  if [[ $docstring =~ $regex ]]; then
    echo "${BASH_REMATCH[1]}"
  else
    echo "${tag}_not_found"
  fi
}

insert_table() {
  local base="$1"
  local type="$(basename "$base")"

  local output="|Name|Reference|\n"
  output+="|-|-|\n"

  for file in $(get_docs_list "$base"); do
    [[ "$file" == _* ]] && continue

    local path="docs/$type/$file.md"
    local title="$(get_doc_title "$path")"
    local project="$(get_meta project "$path")"
    local version="$(get_meta version "$path")"

    output+="|[$title]($path)|\`$project\@$version\`|\n"
  done

  output=$(echo $output | sed 's|/|\\\/|g')
  perl -i -0777 -pe "s/(<!-- $type-start -->).*(<!-- $type-end -->)/\1\n$output\2/gs" README.md
  echo "$output"
}

echo $(insert_table "docs/workflows")
echo $(insert_table "docs/actions")