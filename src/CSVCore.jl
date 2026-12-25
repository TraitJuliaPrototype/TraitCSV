# CSVCore: the trait module. What a reader can produce is open, at two traits:
#   - `CSVCell`: a cell type, any type with Julia's `tryparse(T, cell)`: `Int`, `Float64`, `Bool`, a type of the
#     user's own. Its columns follow: a `Vector{T}`, and a `Vector{Union{Missing, T}}`, where an empty cell is missing.
#   - `CSVColumn{T} <: Column{T}`: a column the reader parses cells into, cell by cell; what it
#     produces is a column of a TraitTables table as it is. The columns of every `CSVCell` join here, and
#     strings; a column that reads its cells another way joins by a membership in its own package or in an
#     extension (InlineStrings' `String15`: ext/TraitCSVInlineStringsExt.jl). A membership invalidates no
#     compiled code of the reader: this is what CSV.jl's package extensions become.
#   - Two readers over the same loops: `readtable` finds each column's type from its cells (the first candidate
#     whose cells all parse); `readschema` takes the columns the program states, by name.
#   - Each attempt runs code compiled per column type: the reader hands the empty column over as the wrapper
#     `compiled_for(c)`, whose code is compiled for the column's type (traits §7.4, §7.6), in a session
#     and in a closed build. No loop is compiled per schema: a schema comes as its columns' names and empty
#     columns (`Fields`). `CSVColumn` erases nothing by default.
module CSVCore
using TraitWorld
using TraitTables: TraitTables, Column, Table
@enforce_fully_typed @trait_module check = bounds
export CSVColumn, CSVCell, CSVError, Fields, addfield!, cellat, parsecell!, emptylike, defaulttypes, addtype!, readtable, readschema

"The cell in the bytes `a` to `b` of the text (empty where `b < a`)."
cellat(s::String, a::Int, b::Int)::SubString{String} = b < a ? SubString(s, 1, 0) : SubString(s, a, thisind(s, b))

"A cell type the reader parses by Julia's `tryparse(T, cell)`, `nothing` where the cell is no `T`. `@implement CSVCell T` makes `T` and `Union{Missing, T}` types of a column."
@trait CSVCell begin
    Base.tryparse(::Type{Self}, cell::SubString{String})::Union{Nothing,Self}
end
@implement CSVCell Int
@implement CSVCell Float64
@implement CSVCell Bool

"A column the reader parses cells into: `parsecell!` appends the cell in the bytes `a` to `b` of `s` (`cellat(s, a, b)`) or returns `false` (the column type does not fit)."
@trait CSVColumn{T} <: Column{T} begin
    T = eltype(Self)
    parsecell!(c::CSVColumn, s::String, a::Int, b::Int)::Bool
    emptylike(c::CSVColumn)::Self
end
@implement CSVColumn{T} Vector{T} where {T <: CSVCell} begin
    parsecell!(c, s, a, b) = (x = tryparse(T, cellat(s, a, b)); x === nothing ? false : (push!(c, x); true))
    emptylike(c) = T[]
end
# columns with missing cells: an empty cell is `missing`
@implement CSVColumn{Union{Missing,T}} Vector{Union{Missing,T}} where {T <: CSVCell} begin
    parsecell!(c, s, a, b) = b < a ? (push!(c, missing); true) :
        (x = tryparse(T, cellat(s, a, b)); x === nothing ? false : (push!(c, x); true))
    emptylike(c) = Union{Missing,T}[]
end
@implement CSVColumn Vector{String} begin
    parsecell!(c, s, a, b) = (push!(c, String(cellat(s, a, b))); true)
    emptylike(c) = String[]
end
@implement CSVColumn Vector{Union{Missing,String}} begin
    parsecell!(c, s, a, b) = (push!(c, b < a ? missing : String(cellat(s, a, b))); true)
    emptylike(c) = Union{Missing,String}[]
end

"The column types tried by default, in order: `Int`, `Float64`, the two with missing cells, `String`."
defaulttypes()::Vector{CSVColumn} = CSVColumn[Int[], Float64[], Union{Missing,Int}[], Union{Missing,Float64}[], String[]]
"Append a candidate column type (an empty column of it) to `types`."
addtype!(types::Vector{CSVColumn}, c::CSVColumn)::Vector{CSVColumn} = (push!(types, c); types)

# --- errors ------------------------------------------------------------------------------------------

"""
    CSVError

A file that does not hold what is read from it. `showerror` gives one line: the file, the line as an editor counts
(0: the file as a whole), the column, and what is wrong there, with the cell.
"""
struct CSVError <: Exception
    file::String
    line::Int
    column::String
    cell::String
    msg::String
end
function Base.showerror(io::IO, e::CSVError)
    print(io, isempty(e.file) ? "CSV text" : e.file)
    e.line > 0 && print(io, ", line ", e.line)
    isempty(e.column) || print(io, ", column ", e.column)
    print(io, ": ", e.msg)
end
"A cell for a message: quoted, a long one cut."
_quoted(cell::String)::String = string('"', length(cell) > 40 ? string(first(cell, 40), "…") : cell, '"')

# --- scanning: the cells' spans, per column (plain code over bytes) --------------------------------

"What a scan finds: the header's names, per column its cells' byte ranges (quotes stripped), and the line each row starts on."
struct Cells
    names::Vector{String}
    spans::Vector{Vector{UnitRange{Int}}}
    lines::Vector{Int}
end

"The cells of CSV text. Blank lines are skipped; a byte-order mark at the start is no part of the first name."
function scan(s::String, delim::UInt8, file::String)::Cells
    b = codeunits(s)
    n = length(b)
    names = String[]
    spans = Vector{UnitRange{Int}}[]
    lines = Int[]
    row = UnitRange{Int}[]
    i = startswith(s, '\ufeff') ? 4 : 1
    line = 1                                                     # the line `i` is on
    header = true
    while i <= n
        # one row
        empty!(row)
        start = line
        while true
            if i <= n && b[i] == UInt8('"')
                a = i + 1
                i = a
                while i <= n && !(b[i] == UInt8('"') && (i == n || b[i+1] != UInt8('"')))
                    b[i] == UInt8('\n') && (line += 1)           # a quoted cell may span lines
                    i += b[i] == UInt8('"') ? 2 : 1
                end
                push!(row, a:i-1)
                i += 1
            else
                a = i
                while i <= n && b[i] != delim && b[i] != UInt8('\n') && b[i] != UInt8('\r')
                    i += 1
                end
                push!(row, a:i-1)
            end
            if i <= n && b[i] == delim
                i += 1
                continue
            end
            break
        end
        while i <= n && (b[i] == UInt8('\r') || b[i] == UInt8('\n'))
            (b[i] == UInt8('\n') || i == n || b[i+1] != UInt8('\n')) && (line += 1)     # "\r\n" ends one line
            i += 1
        end
        length(row) == 1 && isempty(row[1]) && continue          # a blank line
        if header
            append!(names, [String(cellat(s, first(r), last(r))) for r in row])
            append!(spans, [UnitRange{Int}[] for _ in row])
            header = false
        else
            length(row) == length(names) ||
                throw(CSVError(file, start, "", "", "$(length(row)) cells, the header has $(length(names))"))
            for k in eachindex(row)
                push!(spans[k], row[k])
            end
            push!(lines, start)
        end
    end
    return Cells(names, spans, lines)
end

# --- reading: code per candidate column type --------------------------------------------------

"Parse the cells into `c`, up to the first that does not fit: its row, 0 where all do."
function fillcolumn(c::CSVColumn, s::String, spans::Vector{UnitRange{Int}})::Int
    for i in eachindex(spans)
        parsecell!(c, s, first(spans[i]), last(spans[i])) || return i
    end
    return 0
end

"Read CSV text into a table; each column gets the first of `types` whose cells all parse."
function readtable(s::String, delim::UInt8, types::Vector{CSVColumn}, file::String)::Table{Any}
    x = scan(s, delim, file)
    names = x.names
    cols = Column[]
    for k in eachindex(names)
        col = nothing
        for c in types
            e = emptylike(c)
            if fillcolumn(compiled_for(e), s, x.spans[k]) == 0   # the column type's own code: the wrapper, which fills `e`
                col = e
                break
            end
        end
        col === nothing && throw(CSVError(file, 0, names[k], "", "no column type fits its cells"))
        push!(cols, col)
    end
    return Table(names, cols)
end

"A schema as the reader's loops take it: its name, and per field the name, the type as text, and an empty column to fill."
struct Fields
    schema::String
    names::Vector{String}
    types::Vector{String}
    cols::Vector{CSVColumn}
end
Fields(schema::String) = Fields(schema, String[], String[], CSVColumn[])
"Add a field: its name, its type as text, an empty column of it (the door is compiled once, `@nospecialize`)."
Base.@nospecializeinfer function addfield!(f::Fields, name::String, type::String, @nospecialize(c::CSVColumn))::Nothing
    push!(f.names, name)
    push!(f.types, type)
    push!(f.cols, c)
    return nothing
end

"The cell at `r` of a column did not fit `type`: what the file has there, and what the schema wants."
function badcell(file::String, line::Int, cell::String, name::String, type::String, schema::String)::CSVError
    isempty(cell) && return CSVError(file, line, name, cell,
        "the cell is empty, and $schema allows no missing cell here ($name::Union{Missing, $type} does)")
    return CSVError(file, line, name, cell, "$(_quoted(cell)) is no $type")
end

"""
Read the columns a schema names from CSV text, into its empty columns `f.cols`, which are returned filled. A field is
the column of its name, wherever it stands in the file; a column no field names is not read.
"""
function readschema(s::String, delim::UInt8, f::Fields, file::String)::Vector{Column}
    x = scan(s, delim, file)
    out = Column[]
    for k in eachindex(f.names)
        j = findfirst(==(f.names[k]), x.names)
        j === nothing && (j = findfirst(n -> TraitTables.TableCore.samename(n, f.names[k]), x.names))
        j === nothing && throw(CSVError(file, 0, "", "", isempty(x.names) ? "no header line" :
            "no column $(f.names[k]); the columns are $(join(x.names, ", "))"))
        c = f.cols[k]
        i = fillcolumn(compiled_for(c), s, x.spans[j])           # the column type's own code
        if i > 0
            r = x.spans[j][i]
            throw(badcell(file, x.lines[i], String(cellat(s, first(r), last(r))), f.names[k], f.types[k], f.schema))
        end
        push!(out, c)
    end
    return out
end

end
