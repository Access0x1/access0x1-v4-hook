# extend/

Your own files go here, and nowhere else. The template's release hash covers every file outside `extend/` and `deployment.json`, so
anything you add here leaves the template "byte for byte" the reviewed release.

- **A different look:** `extend/theme.css` (override the variables at the top of `app/globals.css`).
- **Your own pages, calls and reads:** `extend/pages/`, `extend/calls.json`, `extend/record.ts`. A page renders its `extend/pages/<slot>`
  if there is one, otherwise the template's page. You can ADD calls to the calls table; you cannot remove or loosen the template's.
- **Packages:** add dependencies in `extend/package.json`, never in the template's `package.json`, so the template's hash never changes.

> This is the extension point in the design (`from-scratch/13`, part C). In this draft only this README exists: the loading of
> `extend/` by the pages is not built yet. Until it is, put nothing here that the pages must read.
