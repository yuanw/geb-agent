import Geb

def main : IO Unit :=
  IO.println s!"geb-kernel {Geb.version}"
