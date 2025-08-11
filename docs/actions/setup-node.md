[:arrow_left: Back home](../../README.md)

<!-- action-docs-all source=".github/actions/setup-node/action.yaml" project="collective-hub/github-workflows/.github/actions/setup-node" version="main" -->
## Setup Node

### Description

Setup Node.js with npm caching

### Inputs

| name | description | required | default |
| --- | --- | --- | --- |
| `node-version` | <p>The Node.js version to use</p> | `true` | `20` |


### Runs

This action is a `composite` action.

### Usage

```yaml
- uses: collective-hub/github-workflows/.github/actions/setup-node@main
  with:
    node-version:
    # The Node.js version to use
    #
    # Required: true
    # Default: 20
```
<!-- action-docs-all source=".github/actions/setup-node/action.yaml" project="collective-hub/github-workflows/.github/actions/setup-node" version="main" -->

[:arrow_left: Back home](../../README.md)