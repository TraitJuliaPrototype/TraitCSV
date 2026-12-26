using Test, TraitCSV, TraitTables, TraitWorld
using InlineStrings: String15

@testset "TraitCSV" begin
    t = TraitCSV.parse("a,b,c,d\n1,2.5,x,7\n2,3.5,\"y, z\",8.5\n\n3,4,w,9\n")
    @test colnames(t) == ["a", "b", "c", "d"]
    cols = TraitTables.TableCore.columnsof(t)
    @test cols isa Vector{Column} && all(c -> c isa CSVColumn, cols)       # parsed columns, kept as parsed
    d = describe(t)
    @test [s.eltype for s in d] == ["Int64", "Float64", "String", "Float64"]
    @test d[1].sum == 6.0 && d[2].mean == 10 / 3
    @test cell(t["c"], 2) == "y, z"
    # the user's choice of column types; String15 from the extension
    t2 = TraitCSV.parse("s,n\nab,1\nthis is longer than fifteen,2\n"; types = [Int[], String15[], String[]])
    @test describe(t2)[1].eltype == "String" && describe(t2)[2].eltype == "Int64"
    t3 = TraitCSV.parse("s\nab\ncd\n"; types = [Int[], String15[], String[]])
    @test describe(t3)[1].eltype == "String15"
    @test occursin("cd", sprint(show, MIME"text/plain"(), t3))          # printed (a String15 cell's text is a String)
    # a conformance by a package that owns neither the trait nor the type is refused (rule 3)
    @test_throws Exception @eval @implement CSVColumn Vector{Bool} begin
        parsecell!(c, s, a, b) = false
        emptylike(c) = Bool[]
    end
    @test_throws CSVError TraitCSV.parse("a,b\n1\n")
    # missing cells: an empty cell, in a column of numbers
    tm = TraitCSV.parse("t,s1,n,tag\n0.1,1.5,1,a\n0.2,,2,b\n0.3,2.5,,\n")
    dm = describe(tm)
    @test [s.eltype for s in dm] == ["Float64", "Option{Float64}", "Option{Int64}", "String"]
    @test dm[2].mean == 2.0 && dm[2].nmissing == 1 && dm[3].nmissing == 1 && dm[4].nmissing == 0
    @test ismissing(cell(tm["s1"], 2)) && cell(tm["tag"], 3) == ""
    path = tempname() * ".csv"
    write(path, "x;y\n1;2\n")
    @test size(TraitCSV.read(path; delim = ';')) == (1, 2)
end

# a column type of the user's own: `true` and `false` cells
struct Flags; v::Vector{Bool}; end
Base.eltype(::Type{Flags}) = Bool                       # the trait's equation T = eltype(Self)
TraitTables.nrows(f::Flags) = length(f.v)
TraitTables.cell(f::Flags, i::Int) = f.v[i]
TraitCSV.CSVCore.parsecell!(f::Flags, s::String, a::Int, b::Int) =
    (x = tryparse(Bool, SubString(s, a, b)); x === nothing ? false : (push!(f.v, x); true))
TraitCSV.CSVCore.emptylike(f::Flags) = Flags(Bool[])
@implement CSVColumn Flags
"Whether `f` holds code compiled for an argument of type `T` first."
compiled_at(f, T) = any(mi -> mi !== nothing && isdefined(mi, :cache) && mi.specTypes <: Tuple{typeof(f), T, Vararg},
                        [mi for m in methods(f) for mi in Base.specializations(m)])
# each attempt at a column type runs code compiled for that type: the reader hands the empty column over as
# the wrapper `compiled_for(c)`, whose code is compiled for the object's type (traits §7.4, §7.6)
@testset "TraitCSV: a column's code per column type" begin
    t = TraitCSV.parse("ok,n\ntrue,1\nfalse,2\n"; types = [Int[], Flags(Bool[]), String[]])
    @test t["ok"] isa Flags && cell(t["ok"], 2) === false && t["n"] == [1, 2]
    @test compiled_at(TraitCSV.CSVCore.fillcolumn, Compiled{Flags})
end

# a schema: a struct, one row's fields
struct Visit
    group::String
    hour::Int
    conc::Option{Float64}
end
struct Strict
    hour::Int
    conc::Float64
end
"A cell type of the user's own, `12 mg`: one membership makes `Dose` and `Option{Dose}` types of a field."
struct Dose; mg::Float64; end
function Base.tryparse(::Type{Dose}, cell::AbstractString)
    endswith(cell, " mg") || return nothing
    x = tryparse(Float64, chopsuffix(cell, " mg"))
    return x === nothing ? nothing : Dose(x)
end
@implement CSVCell Dose
struct Given; dose::Dose; next::Option{Dose}; end
struct Odd; z::Complex{Float64}; end
struct Micro; µg::Float64; end
"The line `showerror` prints for what `f` raises."
errorline(f) = try; f(); "no error" catch e; e isa CSVError || rethrow(); sprint(showerror, e) end

@testset "TraitCSV: a struct is the schema" begin
    text = "id,conc,group,hour\n1,0.5,low,0\n2,,high,1\n3,1.5,low,2\n"
    t = TraitCSV.parse(text, Visit)
    @test t isa Table{Visit} && colnames(t) == ["group", "hour", "conc"]    # by name, in the struct's order; `id` is not read
    @test (@inferred (t -> t.conc)(t)) isa Vector{Option{Float64}} && (@inferred (t -> t.hour)(t)) == [0, 1, 2]
    @test (@inferred t[3]) === Visit("low", 2, 1.5) && ismissing(t[2].conc) && t[2] == Visit("high", 1, missing)
    @test (@inferred TraitCSV.parse(text, Visit)) isa Table{Visit}
    path = tempname() * ".csv"
    write(path, "\ufeff" * replace(text, ',' => ';', "\n" => "\r\n"))      # a byte-order mark, and Windows' line ends
    @test isequal(TraitCSV.read(path, Visit; delim = ';').conc, t.conc)
    # a file without a missing cell has the same type
    @test TraitCSV.parse("group,hour,conc\nlow,0,1.0\n", Visit).conc isa Vector{Option{Float64}}
    @test length(TraitCSV.parse("group,hour,conc\n", Visit)) == 0
    # the schema a file asks for is what it is read with
    @test sprint(print, schema(TraitCSV.parse("group,hour,conc\nlow,0,\nlow,1,2.5\n"), :Visit)) ==
          "struct Visit\n    group::String\n    hour::Int\n    conc::Option{Float64}\nend"
    @test TraitCSV.parse("name\nJosé\nµ\n", @NamedTuple{name::String}).name == ["José", "µ"]
    @test getproperty(TraitCSV.parse("µg\n1.5\n", Micro), :μg) == [1.5]     # Julia's parser reads the micro sign as the Greek letter
end

@testset "TraitCSV: a cell type of the user's own" begin
    t = TraitCSV.parse("dose,next\n12 mg,\n3.5 mg,4 mg\n", Given)
    @test t.dose == [Dose(12.0), Dose(3.5)] && isequal(t.next, [missing, Dose(4.0)])
    @test errorline(() -> TraitCSV.parse("dose,next\n12,\n", Given)) == "CSV text, line 2, column dose: \"12\" is no Dose"
    @test_throws "@implement CSVCell ComplexF64" TraitCSV.parse("z\n1\n", Odd)      # the message says how to declare it
    @test_throws "conc::Option{Float64}" TraitCSV.parse("conc\n1\n", @NamedTuple{conc::Union{Missing,Float64}})     # one form, and the message names it
    @test_throws "a schema is a struct" TraitCSV.parse("z\n1\n", Int)
end

@testset "TraitCSV: a file that does not fit, in one line" begin
    path = joinpath(mktempdir(), "visit.csv")
    line(text, S = Strict) = (write(path, text); replace(errorline(() -> TraitCSV.read(path, S)), path => "visit.csv"))
    @test line("hour,concentration\n1,2\n") == "visit.csv: no column conc; the columns are hour, concentration"
    @test line("hour,conc\n1,2\n9h,2\n") == "visit.csv, line 3, column hour: \"9h\" is no Int"
    @test line("hour,conc\n1,\n") == "visit.csv, line 2, column conc: the cell is empty, and Strict allows no missing cell here (conc::Option{Float64} does)"
    @test line("hour,conc\n1,2\n1\n") == "visit.csv, line 3: 1 cells, the header has 2"
    @test line("") == "visit.csv: no header line"
    # the line is the editor's: a cell over two lines, a blank line, and each kind of line end count
    @test line("note,hour,conc\n\"a\nb\",1,2\n\n\"c\",x,2\n") == "visit.csv, line 5, column hour: \"x\" is no Int"
    @test line("hour,conc\r\n1,2\r\nx,2\r\n") == "visit.csv, line 3, column hour: \"x\" is no Int"
    @test line("hour,conc\n" * "y"^60 * ",2\n") == "visit.csv, line 2, column hour: \"" * "y"^40 * "…\" is no Int"
    e = try; TraitCSV.read(path, Strict) catch e; e end
    @test e isa CSVError && e.line == 2 && e.column == "hour" && e.cell == "y"^60
end

# a schema compiles its accessors, no loop of the reader
@testset "TraitCSV: a second schema compiles no loop" begin
    loops = (TraitCSV.CSVCore.scan, TraitCSV.CSVCore.readschema, TraitCSV.CSVCore.fillcolumn, TraitCSV.CSVCore.addfield!)
    count_() = sum(count(!isnothing, collect(Base.specializations(m))) for f in loops for m in methods(f))
    TraitCSV.parse("group,hour,conc\nlow,0,\n", Visit)
    TraitCSV.parse("hour,conc\n0,1.5\n", Strict)
    n = count_()
    TraitCSV.parse("x,y,z\n0,1.5,a\n", @NamedTuple{z::String, x::Int, y::Float64})
    @test count_() == n
end
