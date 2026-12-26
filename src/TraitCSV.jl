"""
    TraitCSV

A CSV reader written with traits (`CSVCore`), producing TraitTables tables. The column types it
can produce are open: a cell type joins by a membership in `CSVCell`, a column type in `CSVColumn` (InlineStrings'
`String15`, in an extension); neither invalidates compiled code of the reader. This module is the ordinary layer:
`TraitCSV.read(path)` to look at a file, `TraitCSV.read(path, Visit)` for a program, whose struct `Visit` is the schema.
"""
module TraitCSV
using TraitWorld
using TraitTables: TraitTables, Table

include("CSVCore.jl")
using .CSVCore
export CSVColumn, CSVCell, CSVError, Option

"""
    TraitCSV.read(path, S; delim = ',') -> Table{S}

Read a CSV file of a known schema: `S` is a struct, one row's fields.

    struct Visit
        group::String
        hour::Int
        conc::Option{Float64}
    end
    t = TraitCSV.read("visit1.csv", Visit)

- A field is the column of its name, in any order; a column that no field names is not read.
- A cell may be empty only where the field's type allows it: `Option{T}`.
- `t.conc` is a `Vector{Option{Float64}}`, in a session and in a built program; `t[i]` is a `Visit`.
- A file that does not fit raises a [`CSVError`](@ref): one line with the file, the line, the column and the cell.
- A field's type is `String`, or any type with `tryparse` that is declared a cell type: `@implement CSVCell T`.

To find the struct for a file, read it without one, `t = TraitCSV.read("visit1.csv")`: at the prompt `@schema Visit t`
defines it, and `schema(t, :Visit)` prints it.
"""
function read(path::AbstractString, ::Type{S}; delim::Union{Char,UInt8} = ',') where {S}
    f = _fields(S)
    return Table{S}(f.names, CSVCore.readschema(Base.read(path, String), UInt8(delim), f, String(path)))
end
"Read CSV text of a known schema (see `TraitCSV.read`)."
function parse(text::AbstractString, ::Type{S}; delim::Union{Char,UInt8} = ',') where {S}
    f = _fields(S)
    return Table{S}(f.names, CSVCore.readschema(String(text), UInt8(delim), f, ""))
end

# What is compiled for a schema: this one function, which lists the struct's fields for the reader's loops.
# Rust's `derive(Deserialize)` and Swift's `Codable` write such code per struct too.
@generated function _fields(::Type{S}) where {S}
    isconcretetype(S) && isstructtype(S) && fieldcount(S) > 0 ||
        return :(throw(ArgumentError($("a schema is a struct with a field for each column, not $S"))))
    add = Any[]
    for n in fieldnames(S)
        T = fieldtype(S, n)
        type = TraitTables.TableCore.typetext(TraitTables.Schemas.valuetype(T))
        push!(add, :(CSVCore.addfield!(f, $(String(n)), $type, _column(Vector{$T}, $(String(n))))))
    end
    return quote
        f = CSVCore.Fields($(string(nameof(S))))
        $(add...)
        return f
    end
end
@inline function _column(::Type{V}, name::String) where {V}
    c = V()
    return c isa CSVColumn ? c : _nocolumntype(eltype(V), name)
end
@noinline _nocolumntype(@nospecialize(T), name::String) = throw(ArgumentError(T isa Union && Missing <: T ?
    "field $name: a cell that may be empty is an `Option{T}`, not a union: $name::Option{$(TraitTables.TableCore.typetext(Base.nonmissingtype(T)))}" :
    "field $name: no cell is read as $T. Declare how: define tryparse(::Type{$T}, cell::AbstractString), then @implement CSVCell $T"))

"""
    TraitCSV.read(path; delim = ',', types = nothing) -> Table

Read a CSV file to look at it. Each column gets the first column type in `types` whose cells all parse: by
default `Int`, `Float64`, `Option{Int}`, `Option{Float64}` (an empty cell is missing), `String`. `types` lists empty columns of the candidate types, in order,
for instance `[Int[], Float64[], String15[], String[]]`.

The file decides the types here, so a program that is built or reads more than one file states them:
`TraitCSV.read(path, Visit)`.
"""
function read(path::AbstractString; delim::Union{Char,UInt8} = ',', types = nothing)
    return CSVCore.readtable(Base.read(path, String), UInt8(delim), _types(types), String(path))
end
"Read CSV text (see `TraitCSV.read`)."
function parse(text::AbstractString; delim::Union{Char,UInt8} = ',', types = nothing)
    return CSVCore.readtable(String(text), UInt8(delim), _types(types), "")
end
_types(::Nothing) = CSVCore.defaulttypes()
function _types(types)
    ts = CSVColumn[]
    for c in types
        CSVCore.addtype!(ts, c)
    end
    return ts
end

# a precompile workload, run while the package image is built: every default column type, quoted
# cells, and a file
if Base.generating_output(true)
    let
    t = parse("a,b,c\n1,2.5,x\n2,3.5,\"y, z\"\n")
    TraitTables.summary_text(t)
    TraitTables.summary_text(parse("a,b,c\n1,,x\n,3.5,y\n2,1.5,z\n"))        # missing cells
    path = tempname() * ".csv"
    Base.write(path, "x,y\n0.1,1\n0.2,2\n")
    TraitTables.summary_text(read(path))
    S = @NamedTuple{x::Float64, y::Int}                                     # a schema's columns, each with and without gaps
    read(path, S)
    for f in ("x,y\n0.1,\n", "x,y\n0.1,a\n", "x\n0.1\n")
        try; parse(f, S) catch e; sprint(showerror, e) end
    end
    parse("a,b,c,d,e\n1,2.5,,x,\n,,y,z,true\n",
          @NamedTuple{a::Option{Int}, b::Option{Float64}, c::Option{String}, d::String, e::Option{Bool}})
    parse("a\ntrue\n", @NamedTuple{a::Bool})
    rm(path; force = true)
    end
end

end
