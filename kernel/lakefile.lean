import Lake
open Lake DSL

package GebKernel

@[default_target]
lean_lib Geb where
  globs := #[.andSubmodules `Geb]

@[default_target]
lean_exe «geb-kernel» where
  root := `Main
