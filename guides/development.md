---
title: Development
description: How to run the specs, and what to keep in step
tags: [development]
---

# Development

```sh
shards install
crystal spec
```

Generated schemas must match what `JSON::Serializable` reads and writes.
