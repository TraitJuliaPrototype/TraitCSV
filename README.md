# TraitCSV

A CSV reader written with traits, producing TraitTables tables. What it can produce is open: a cell type joins by a membership in `CSVCell`, a column type by one in `CSVColumn`, in its own package or in an extension; a membership invalidates no compiled code of the reader. This is what CSV.jl's package extensions become.

## Use

```julia
t = TraitCSV.read("visit1.csv")         # to look: the file decides the types
@schema Visit t                         # at the prompt: defines the struct the file asks for, and shows it:
# struct Visit
#     group::String
#     hour::Int
#     conc::Union{Missing, Float64}
# end
t = TraitCSV.read("visit1.csv", Visit)  # in a program: the struct decides
t.conc                                  # a Vector{Union{Missing, Float64}}, in a session and in a built program
```

- **In a file, write the struct.** `schema(t, :Visit)` prints it to paste; `@schema` (TraitTables) is for the prompt, and a program built from the session holds the struct it defined.
- **A field is the column of its name,** in any order. A column that no field names is not read.
- **A cell may be empty only where the field says so:** `Union{Missing, T}`.
- **A file that does not fit** raises a `CSVError`, one line with the file, the line, the column and the cell: `visit.csv, line 3, column hour: "9h" is no Int`. Its fields `file`, `line`, `column`, `cell` and `msg` are strings and a number.
- **A cell type of your own** needs `tryparse` and a membership: `@implement CSVCell Dose`. Then `dose::Dose` and `dose::Union{Missing, Dose}` are fields.

## The package

- **`TraitCSV`** (`src/TraitCSV.jl`): the ordinary layer. `TraitCSV.read(path, S; delim = ',')` and `TraitCSV.parse(text, S)` return a `TraitTables.Table{S}`; `TraitCSV.read(path; delim = ',', types = nothing)` and `TraitCSV.parse(text; …)` a `Table` whose types the file decides. One generated function lists a struct's fields for the reader.
- **`CSVCore`** (`src/CSVCore.jl`): the trait module (`@trait_module`).
  - `@trait CSVCell`: a cell type, any with `tryparse(T, cell)`. Members: `Int`, `Float64`, `Bool`.
  - `@trait CSVColumn{T} <: Column{T}`: a column the reader parses cells into, with the operations `parsecell!(c, s, a, b)::Bool` and `emptylike(c)::Self`, and `T = eltype(Self)`.
  - Members: `Vector{T}` and `Vector{Union{Missing,T}}` of every `CSVCell`, by two families; the vectors of `String` and `Union{Missing,String}`.
  - `defaulttypes()`, `addtype!(types, c)`: the candidate column types, as empty columns in a `Vector{CSVColumn}`; `readtable(s, delim, types, file)`.
  - `Fields`, `addfield!`, `readschema(s, delim, fields, file)`: a schema as names and empty columns, so the loops are compiled per column type and not per schema.
  - `CSVError`.
- **The extension** `TraitCSVInlineStringsExt` (`ext/`): `Vector{String15}` joins `CSVColumn` when InlineStrings is loaded.

**Reading.** A byte scan finds each column's cells. Per column, the candidate column types are tried in order (by default `Int`, `Float64`, the two with missing cells, `String`); the first whose cells all parse is taken. With a schema, each field's column is read at its type. Quoted cells may hold the delimiter and line ends; a doubled quote in one stays doubled. An empty cell is `missing` in a numeric column and an empty string in a column of strings.

## How it uses the design

- A schema compiles one function, `read` or `parse` at the struct. The tests check that a second schema adds no instance of a loop.
- `CSVColumn` erases nothing by default (no `@default_dynamic`). The candidate columns are plain members in a container typed by the trait.
- The reader hands each candidate's empty column over as the wrapper, `compiled_for(emptylike(c))`, to `fillcolumn`, which parses the cells into it (`src/CSVCore.jl`). In a session the wrapper is made for the column's type, and `fillcolumn` runs code compiled for it. In a trimmed build the wrapper's constructor branches over the column types the program uses; the build does not yet carry the branches on to `fillcolumn` where there are more than three (the design repository's open issue 242). The table gets the filled column itself, not the wrapper.
- The tests read into a column type of their own (`Flags`) and check that the reader's code was compiled for it, at `Compiled{Flags}` (`test/runtests.jl`).

## Running

From the workspace root:

```sh
source env.sh
julia-next/julia --project=TraitCSV -e 'using Pkg; Pkg.test()'
```

The tests read files with and without the extension, refuse a membership declared by a package that owns neither the trait nor the type, and read missing cells.

## Results

The current numbers, each against plain Julia or Python, are in the design repository's `writeup/design/evidence.md`. The suites' last results are in its `writeup/state.md` §3.

- Tests: 14 pass on `julia-unified` (2026-11-08, `unified` f90d152208; `experiments/implementation/stack/logs/w104-slice1-TraitCSV.log`).
- Tests on `julia-next`: 16 pass in 2 testsets (2026-11-18, `next` 02139b2168, TraitWorld 3e64ede; `experiments/implementation/w156/logs/after-csv.log`).

## The design

- The design: the design repository's `writeup/reference/` (traits, facts, compiler, lowering).
- The lessons of the ports: `writeup/intro/porting.md`.
- TraitReport (`../TraitReport/`) reads with this package in its form with traits.
