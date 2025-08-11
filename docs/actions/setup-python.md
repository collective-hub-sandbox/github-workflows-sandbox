[:arrow_left: Back home](../../README.md)

<!-- action-docs-all source=".github/actions/setup-python/action.yaml" project="collective-hub/github-workflows/.github/actions/setup-python" version="main" -->
## Setup Python

### Description

Setup python with Pipenv

### Inputs

| name | description | required | default |
| --- | --- | --- | --- |
| `python-version` | <p>The python version to use</p> | `true` | `3.11.10` |


### Runs

This action is a `composite` action.

### Usage

```yaml
- uses: collective-hub/github-workflows/.github/actions/setup-python@main
  with:
    python-version:
    # The python version to use
    #
    # Required: true
    # Default: 3.11.10
```
<!-- action-docs-all source=".github/actions/setup-python/action.yaml" project="collective-hub/github-workflows/.github/actions/setup-python" version="main" -->

[:arrow_left: Back home](../../README.md)