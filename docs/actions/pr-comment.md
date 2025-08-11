[:arrow_left: Back home](../../README.md)

<!-- action-docs-all source=".github/actions/pr-comment/action.yaml" project="collective-hub/github-workflows/.github/actions/pr-comment" version="main" -->
## PR Comment

### Description

Post or update a comment on a GitHub Pull Request

### Inputs

| name | description | required | default |
| --- | --- | --- | --- |
| `content` | <p>Comment content (can be a string or path to a file)</p> | `true` | `""` |
| `identifier` | <p>Unique identifier to find/update existing comments (optional)</p> | `false` | `""` |
| `github-token` | <p>GitHub token for API access</p> | `false` | `${{ github.token }}` |


### Runs

This action is a `composite` action.

### Usage

```yaml
- uses: collective-hub/github-workflows/.github/actions/pr-comment@main
  with:
    content:
    # Comment content (can be a string or path to a file)
    #
    # Required: true
    # Default: ""

    identifier:
    # Unique identifier to find/update existing comments (optional)
    #
    # Required: false
    # Default: ""

    github-token:
    # GitHub token for API access
    #
    # Required: false
    # Default: ${{ github.token }}
```
<!-- action-docs-all source=".github/actions/pr-comment/action.yaml" project="collective-hub/github-workflows/.github/actions/pr-comment" version="main" -->

[:arrow_left: Back home](../../README.md)