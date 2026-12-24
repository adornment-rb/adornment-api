# Plan

What is still to be implemented. What is done is in the CHANGELOG.

- **`Body[Any]`** passes infinity (`1e400`) and invalid UTF-8 to the action. Returned in an `Any` output field, they
  are a 500. Wanted: a 422, as for a typed field.
- **A JSON:API `Body` without a JSON:API `Output`** does not negotiate, so another media type is answered no 415.
- **The digits of an Integer in a form** have no limit; those of a JSON number have (10 000).
- **The description of a response header**: `headers: { "X-Total" => Integer }` has no place for one.
