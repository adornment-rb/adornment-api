# Plan

What is still to be implemented. What is done is in the CHANGELOG.

Checked on 2026-12-26 (Ruby 4.0.5, adornment-core 0.1.3 and adornment-model 0.2.3).

## Open

- **The description of a response header.** `headers: { "X-Total" => Integer }` has no place for one, in an `Output` or an
  `HTTPError`. A `Header` already carries a type and a description: `headers: { "X-Total" => Header[Integer, description: "All items"] }`
  would add no new name. To decide: that form, and what its other options (`alias:`, `default:`, `ge:`) mean there.

## OpenAPI

What OpenAPI 3.1 can say and the document cannot, compared on 2026-12-26 with the 3.1.2 and 3.2.0 texts. In this order.

1. **Fields of the document.** In this gem alone, mostly new keys in options that exist:
   - `info:` takes `contact:` (`name:`, `url:`, `email:`), `license:` (`name:`, and `identifier:` or `url:`) and
     `terms_of_service:`. Now it takes `title:`, `version:`, `summary:` and `description:`.
   - `servers:` takes `variables:` (`default:`, `enum:`, `description:`), each one named in the `url:`.
   - External docs, for the app and for a tag. To decide: the name of the app's option, and whether a value of `tag_docs:` may
     be a Hash (`{ description:, external_docs: }`) beside the String it is now.
   - A mistake in any of them is an error of `App[...]`, as it is for the keys there are.
   - The schema of a file. `Output File` writes `format: binary`, as OpenAPI 3.0 has it: in 3.1 raw bytes have a
     `contentMediaType` and no `type`. An upload has the `contentMediaType`, and `type: string` too. The README says
     `format: binary` of both.
2. **Keywords of a model's field.** In adornment-model, for all three engines. A proposal first:
   - `format:` of a String (`uuid`, `email`, `uri`). To decide: whether it validates the text or only documents it. On a
     Time and a Date `format:` already says what text is read.
   - `multiple_of:` of a number and `unique_items:` of a list, which validate.
   - A `discriminator` for an `AnyOf` of models: the field that says which one a value is. The errors are then
     that model's own; now any mistake inside a member is "Input should match one of the accepted types".
   - `readOnly` and `writeOnly`, and a decimal type.

Left until an app needs them: `webhooks`, and `x-` fields outside an operation; several media types for one status, `4XX` and
`default` responses, `links` and named examples; a request body that is neither JSON nor a form, and the file types an upload
allows; `style:` and `explode:` of a parameter, and a list in a path; `TRACE`; and all of 3.2. Of that, the schema of a
stream's items (`itemSchema`: server-sent events, JSON Lines) is the first to look at again.
