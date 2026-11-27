(* ==========================================================================
   bigraph.ml -- a small, single-file teaching implementation of Milner's
   bigraphs and bigraphical reactive systems (BRS), in plain OCaml.

     Run:      ocaml bigraph.ml
     Compile:  ocamlopt bigraph.ml -o bigraph && ./bigraph

   Standard library only.

   References (the terminology follows these):
     R. Milner, "The Space and Motion of Communicating Agents" (CUP 2009)
     O. H. Jensen & R. Milner, "Bigraphs and mobile processes (revised)",
       Cambridge TR-580 (2004)
     B. Archibald, M. Calder, M. Sevegnani, "Practical Modelling with
       Bigraphs" (arXiv:2405.20745, 2024) -- the BigraphER term syntax.

   A bigraph  B : <m, X> -> <n, Y>  is two independent structures on one
   set of nodes:

     * the PLACE GRAPH: a forest.  There are n roots ("regions") and m holes
       ("sites").  Every node and every site has a parent, which is either
       a node or a region.  Acyclic.

     * the LINK GRAPH: a hypergraph.  Every node has as many ports as the
       arity of its control.  Each "point" (a port, or an inner name in X)
       is mapped to a "link": either a closed edge or an outer name in Y.

   The inner face <m, X> says what can be plugged INTO the bigraph
   (m places, names X); the outer face <n, Y> what it offers OUTWARDS.
   A "ground" bigraph (an agent / a state) has inner face <0, {}>.

   Layout of this file:
     1. Signatures and the bigraph data type
     2. Well-formedness checking
     3. Elementary bigraphs (identities, ions, atoms, merges, closures,
        substitutions)
     4. Operations: composition, tensor product, parallel product,
        merge product, nesting, closing and renaming names
     5. Pretty printing (BigraphER-style terms, plus a detailed listing)
     6. Matching a redex in an agent
     7. Reaction rules, instantiation maps and rewriting
     8. Demo
   ========================================================================== *)

let sprintf = Printf.sprintf

(* ------------------------------------------------------------------------ *)
(* 1. Signatures and the bigraph data type                                    *)
(* ------------------------------------------------------------------------ *)

(* A control is a node "kind": a name and an arity (number of ports).
   - [active]: reactions may happen INSIDE a node with this control.
     A passive control (e.g. a CCS prefix "send.P") freezes its contents.
   - [atomic]: the node may not contain anything (no children, no sites). *)
type control = { name : string; arity : int; active : bool; atomic : bool }

let control ?(active = true) ?(atomic = false) name arity =
  if arity < 0 then invalid_arg "control: negative arity";
  { name; arity; active; atomic }

(* Where a node or a site sits: under a region (root) or under a node. *)
type place = Root of int | Node of int

(* What a point (port or inner name) is attached to. *)
type link = Edge of int | Name of string

(* Nodes are numbered 0 .. k-1, sites 0 .. m-1, regions 0 .. n-1 and edges
   0 .. e-1.  Numbering is an implementation detail: bigraphs are really
   considered equal up to renaming nodes and edges ("support translation"). *)
type t = {
  ctrl    : control array;          (* control of node v                    *)
  prnt    : place array;            (* parent of node v                     *)
  sprnt   : place array;            (* parent of site s (length = m)        *)
  regions : int;                    (* n                                    *)
  ports   : link array array;       (* ports.(v).(i): link of port i of v   *)
  inner   : (string * link) list;   (* inner name x -> its link (X = keys)  *)
  outer   : string list;            (* outer names Y, sorted, no duplicates *)
  edges   : int;                    (* number of (closed) edges             *)
}

exception Bigraph_error of string
let fail fmt = Printf.ksprintf (fun s -> raise (Bigraph_error s)) fmt

let sort_names l = List.sort_uniq compare l
let inner_names b = List.map fst b.inner
let num_nodes b = Array.length b.ctrl
let num_sites b = Array.length b.sprnt
let names_str l = "{" ^ String.concat "," l ^ "}"

let interface_str b =
  sprintf "<%d, %s> -> <%d, %s>"
    (num_sites b) (names_str (inner_names b)) b.regions (names_str b.outer)

(* ------------------------------------------------------------------------ *)
(* 2. Well-formedness                                                          *)
(* ------------------------------------------------------------------------ *)

(* Remove idle edges (edges no point is attached to) and renumber the rest.
   Milner's theory mostly works with "lean" bigraphs, which have no idle
   edges, so every constructor below normalises with [gc]. *)
let gc b =
  let used = Array.make b.edges false in
  let mark = function Edge e -> used.(e) <- true | Name _ -> () in
  Array.iter (Array.iter mark) b.ports;
  List.iter (fun (_, l) -> mark l) b.inner;
  let renum = Array.make b.edges (-1) and n = ref 0 in
  Array.iteri (fun e u -> if u then (renum.(e) <- !n; incr n)) used;
  let f = function Edge e -> Edge renum.(e) | l -> l in
  { b with ports = Array.map (Array.map f) b.ports;
           inner = List.map (fun (x, l) -> (x, f l)) b.inner;
           edges = !n }

(* Check every structural invariant, raising [Bigraph_error] with a readable
   message if one is broken.  Returns the bigraph unchanged on success. *)
let check b =
  let k = num_nodes b in
  if Array.length b.prnt <> k || Array.length b.ports <> k then
    fail "internal: node arrays have inconsistent lengths";
  let place_ok what = function
    | Root r ->
      if r < 0 || r >= b.regions then
        fail "%s is placed in region %d, but there are only %d regions"
          what r b.regions
    | Node v ->
      if v < 0 || v >= k then fail "%s has a non-existent parent node v%d" what v;
      if b.ctrl.(v).atomic then
        fail "%s is placed inside node v%d, but control %s is atomic"
          what v b.ctrl.(v).name in
  Array.iteri (fun v p -> place_ok (sprintf "node v%d (%s)" v b.ctrl.(v).name) p) b.prnt;
  Array.iteri (fun s p -> place_ok (sprintf "site $%d" s) p) b.sprnt;
  (* Acyclicity: walking up from any node must reach a region in < k steps. *)
  Array.iteri (fun v _ ->
      let rec up p steps = match p with
        | Root _ -> ()
        | Node u ->
          if steps > k then fail "the place graph has a cycle through node v%d" v
          else up b.prnt.(u) (steps + 1) in
      up b.prnt.(v) 0) b.prnt;
  let link_ok what = function
    | Edge e -> if e < 0 || e >= b.edges then fail "%s points at missing edge %d" what e
    | Name y ->
      if not (List.mem y b.outer) then
        fail "%s is linked to %s, which is not an outer name %s"
          what y (names_str b.outer) in
  Array.iteri (fun v ps ->
      let c = b.ctrl.(v) in
      if Array.length ps <> c.arity then
        fail "node v%d (%s) has %d ports but its control has arity %d"
          v c.name (Array.length ps) c.arity;
      Array.iteri (fun i l -> link_ok (sprintf "port %d of v%d (%s)" i v c.name) l) ps)
    b.ports;
  List.iter (fun (x, l) -> link_ok ("inner name " ^ x) l) b.inner;
  if List.length (sort_names (inner_names b)) <> List.length b.inner then
    fail "duplicate inner names in %s" (names_str (inner_names b));
  if sort_names b.outer <> b.outer then fail "internal: outer names not sorted/unique";
  b

(* Smart constructor: normalise and check. *)
let make b =
  check (gc { b with inner = List.sort compare b.inner; outer = sort_names b.outer })

(* ------------------------------------------------------------------------ *)
(* 3. Elementary bigraphs                                                      *)
(* ------------------------------------------------------------------------ *)

(* id_<m,X> : <m,X> -> <m,X>.  Site i sits in region i; name x links to x. *)
let id m names =
  let names = sort_names names in
  make { ctrl = [||]; prnt = [||]; sprnt = Array.init m (fun i -> Root i);
         regions = m; ports = [||];
         inner = List.map (fun x -> (x, Name x)) names; outer = names; edges = 0 }

(* The empty bigraph epsilon = id_<0,{}>, the unit of the tensor product. *)
let epsilon = id 0 []

(* merge_n : <n,{}> -> <1,{}> puts n sites side by side in ONE region. *)
let merge n =
  make { ctrl = [||]; prnt = [||]; sprnt = Array.make n (Root 0); regions = 1;
         ports = [||]; inner = []; outer = []; edges = 0 }

(* "1" = merge_0: a single empty region (the barren root). *)
let one = merge 0

(* A single hole: id_1.  Written $i in terms; sites are numbered left to
   right in the order bigraphs are combined. *)
let site = id 1 []

let check_arity c names =
  if List.length names <> c.arity then
    fail "control %s has arity %d but was given %d names %s"
      c.name c.arity (List.length names) (names_str names)

(* A discrete ion K_{y1..yk} : <1,{}> -> <1,{y1..yk}> -- one node holding
   one site, each port linked to the corresponding outer name. *)
let ion c names =
  check_arity c names;
  if c.atomic then fail "control %s is atomic: use [atom], not [ion]" c.name;
  make { ctrl = [| c |]; prnt = [| Root 0 |]; sprnt = [| Node 0 |]; regions = 1;
         ports = [| Array.of_list (List.map (fun y -> Name y) names) |];
         inner = []; outer = names; edges = 0 }

(* An atom: a node with no site inside, so a ground bigraph <0,{}> -> <1,Y>. *)
let atom c names =
  check_arity c names;
  make { ctrl = [| c |]; prnt = [| Root 0 |]; sprnt = [||]; regions = 1;
         ports = [| Array.of_list (List.map (fun y -> Name y) names) |];
         inner = []; outer = names; edges = 0 }

(* Closure /x : <0,{x}> -> <0,{}> -- an edge with the inner name x on it. *)
let closure x =
  make { ctrl = [||]; prnt = [||]; sprnt = [||]; regions = 0; ports = [||];
         inner = [ (x, Edge 0) ]; outer = []; edges = 1 }

(* Substitution  y1/X1 || y2/X2 ... : <0, X1 u X2 ..> -> <0, {y1,y2,..}>.
   [subst [("y", ["a";"b"])]] links inner names a and b to outer name y.
   [subst [("y", [])]] is "y/", an idle outer name. *)
let subst pairs =
  let inner = List.concat_map (fun (y, xs) -> List.map (fun x -> (x, Name y)) xs) pairs in
  make { ctrl = [||]; prnt = [||]; sprnt = [||]; regions = 0; ports = [||];
         inner; outer = List.map fst pairs; edges = 0 }

let idle names = subst (List.map (fun y -> (y, [])) names)

(* ------------------------------------------------------------------------ *)
(* 4. Operations                                                               *)
(* ------------------------------------------------------------------------ *)

(* Composition G o F.  Requires outer face of F = inner face of G.
   Region i of F is plugged into site i of G, and every outer name x of F
   is joined to whatever inner name x of G is linked to.  Nodes and edges
   of the result are those of G followed by those of F. *)
let compose g f =
  if f.regions <> num_sites g then
    fail "cannot compose G o F: G has %d sites but F has %d regions"
      (num_sites g) f.regions;
  if f.outer <> inner_names g then
    fail "cannot compose G o F: outer names of F %s differ from inner names of G %s"
      (names_str f.outer) (names_str (inner_names g));
  let kg = num_nodes g in
  (* a root of F becomes the parent of the corresponding site of G *)
  let fplace = function Node v -> Node (v + kg) | Root r -> g.sprnt.(r) in
  let flink = function Edge e -> Edge (e + g.edges) | Name x -> List.assoc x g.inner in
  make { ctrl = Array.append g.ctrl f.ctrl;
         prnt = Array.append g.prnt (Array.map fplace f.prnt);
         sprnt = Array.map fplace f.sprnt;
         regions = g.regions;
         ports = Array.append g.ports (Array.map (Array.map flink) f.ports);
         inner = List.map (fun (x, l) -> (x, flink l)) f.inner;
         outer = g.outer; edges = g.edges + f.edges }

(* Juxtaposition: put A and B side by side.  Regions, sites, nodes and edges
   of B are numbered after those of A.  Inner names must always be
   disjoint; outer names must be disjoint for the tensor product, but may be
   shared in the parallel product (shared outer names get joined). *)
let juxt ~share_outer what a b =
  let common l1 l2 = List.filter (fun x -> List.mem x l2) l1 in
  (match common (inner_names a) (inner_names b) with
   | [] -> ()
   | c -> fail "%s: inner names must be disjoint, both sides have %s" what (names_str c));
  (if not share_outer then
     match common a.outer b.outer with
     | [] -> ()
     | c -> fail "%s: outer names must be disjoint, both sides have %s \
                  (use the parallel product || to share names)" what (names_str c));
  let ka = num_nodes a in
  let pl = function Node v -> Node (v + ka) | Root r -> Root (r + a.regions) in
  let lk = function Edge e -> Edge (e + a.edges) | n -> n in
  make { ctrl = Array.append a.ctrl b.ctrl;
         prnt = Array.append a.prnt (Array.map pl b.prnt);
         sprnt = Array.append a.sprnt (Array.map pl b.sprnt);
         regions = a.regions + b.regions;
         ports = Array.append a.ports (Array.map (Array.map lk) b.ports);
         inner = a.inner @ List.map (fun (x, l) -> (x, lk l)) b.inner;
         outer = a.outer @ b.outer; edges = a.edges + b.edges }

(* Tensor product A (x) B: disjoint juxtaposition. *)
let tensor a b = juxt ~share_outer:false "tensor product" a b

(* Parallel product A || B: like tensor, but outer names may be shared. *)
let par a b = juxt ~share_outer:true "parallel product" a b

(* Merge (prime) product A | B = merge o (A || B): all regions become one. *)
let merge_prod a b =
  let p = par a b in
  let squash = function Root _ -> Root 0 | n -> n in
  make { p with prnt = Array.map squash p.prnt; sprnt = Array.map squash p.sprnt;
                regions = 1 }

(* Nesting F.G = (F || id_Y) o G, where Y are G's outer names: G goes inside
   F, and G's names stay visible on the outside. *)
let nest f g =
  if f.inner <> [] then fail "nesting F.G requires F to have no inner names";
  compose (par f (id 0 g.outer)) g

(* Close outer name x into an edge: (/x || id) o B. *)
let close x b =
  if not (List.mem x b.outer) then
    fail "cannot close %s: not an outer name of %s" x (interface_str b);
  compose (tensor (closure x) (id b.regions (List.filter (( <> ) x) b.outer))) b

(* Rename outer names: [rename [("a","wifi")] b].  Names not mentioned are
   kept.  Several old names may be renamed to the same new one (that joins
   their links -- a non-injective substitution). *)
let rename pairs b =
  let target x = try List.assoc x pairs with Not_found -> x in
  let groups =
    List.map (fun y -> (y, List.filter (fun x -> target x = y) b.outer))
      (sort_names (List.map target b.outer)) in
  compose (tensor (id b.regions []) (subst groups)) b

(* Infix notation, chosen so precedences come out right in OCaml:
     k ^. p     nesting K.P       (binds tighter, right-associative)
     a <|> b    merge product     a | b
     a <||> b   parallel product  a || b
     a <*> b    tensor product                                        *)
let ( ^. ) = nest
let ( <|> ) = merge_prod
let ( <||> ) = par
let ( <*> ) = tensor

(* ------------------------------------------------------------------------ *)
(* 5. Pretty printing                                                         *)
(* ------------------------------------------------------------------------ *)

type child = CN of int | CS of int    (* a child is a node or a site *)

(* Children of every node and every region. *)
let children b =
  let kids = Array.make (num_nodes b) [] and rkids = Array.make b.regions [] in
  let add p c = match p with
    | Root r -> rkids.(r) <- c :: rkids.(r)
    | Node v -> kids.(v) <- c :: kids.(v) in
  Array.iteri (fun s p -> add p (CS s)) b.sprnt;
  Array.iteri (fun v p -> add p (CN v)) b.prnt;
  (Array.map List.rev kids, Array.map List.rev rkids)

let edge_name e = sprintf "e%d" e
let link_str = function Name y -> y | Edge e -> edge_name e

(* BigraphER-like syntax:
     K{x,y}        a node with its links (closed edges are shown as e0, e1..)
     K.P           nesting           P | Q    merge (same region)
     P || Q        separate regions  $i       site i      1   empty region
     /e0 (...)     closure of edge e0
   Siblings are sorted alphabetically so printing is deterministic. *)
let to_string b =
  let kids, rkids = children b in
  let rec child = function
    | CS s -> "$" ^ string_of_int s
    | CN v ->
      let c = b.ctrl.(v) in
      let head =
        if c.arity = 0 then c.name
        else c.name ^ "{" ^ String.concat "," (Array.to_list (Array.map link_str b.ports.(v))) ^ "}" in
      (match kids.(v) with
       | [] -> head
       | [ x ] -> head ^ "." ^ child x
       | xs -> head ^ ".(" ^ prime xs ^ ")")
  and prime = function
    | [] -> "1"
    | xs -> String.concat " | " (List.sort compare (List.map child xs)) in
  let body =
    if b.regions = 0 then "" else String.concat " || " (Array.to_list (Array.map prime rkids)) in
  let body =
    if b.edges = 0 then body
    else
      String.concat " " (List.init b.edges (fun e -> "/" ^ edge_name e))
      ^ (if body = "" then "" else " (" ^ body ^ ")") in
  let body = if body = "" then "epsilon" else body in
  match b.inner with
  | [] -> body
  | inn ->
    body ^ "   [inner names: "
    ^ String.concat ", " (List.map (fun (x, l) -> x ^ "->" ^ link_str l) inn) ^ "]"

(* A detailed listing: the place graph as an indented tree, then the links. *)
let describe b =
  let buf = Buffer.create 256 in
  let add fmt = Printf.ksprintf (Buffer.add_string buf) fmt in
  add "  interface %s\n" (interface_str b);
  let kids, rkids = children b in
  let rec show depth = function
    | CS s -> add "  %s$%d (site)\n" (String.make (2 * depth) ' ') s
    | CN v ->
      let c = b.ctrl.(v) in
      add "  %sv%d:%s%s%s\n" (String.make (2 * depth) ' ') v c.name
        (if c.arity = 0 then ""
         else " ports[" ^ String.concat "," (Array.to_list (Array.map link_str b.ports.(v))) ^ "]")
        ((if c.atomic then " (atomic)" else "") ^ (if c.active then "" else " (passive)"));
      List.iter (show (depth + 1)) kids.(v) in
  Array.iteri (fun r cs -> add "  region %d\n" r; List.iter (show 1) cs) rkids;
  (* link graph: for each link, the points on it *)
  let links = List.init b.edges (fun e -> Edge e) @ List.map (fun y -> Name y) b.outer in
  List.iter (fun l ->
      let pts = ref [] in
      Array.iteri (fun v ps -> Array.iteri (fun i l' ->
          if l' = l then pts := sprintf "v%d.%d" v i :: !pts) ps) b.ports;
      List.iter (fun (x, l') -> if l' = l then pts := ("inner " ^ x) :: !pts) b.inner;
      add "  link %-8s %s: %s\n" (link_str l)
        (match l with Edge _ -> "(edge) " | Name _ -> "(outer)")
        (match List.rev !pts with [] -> "idle" | p -> String.concat ", " p))
    links;
  Buffer.contents buf

let print_bigraph label b =
  Printf.printf "%s : %s\n    %s\n" label (interface_str b) (to_string b)

(* ------------------------------------------------------------------------ *)
(* 6. Matching                                                                 *)
(* ------------------------------------------------------------------------ *)

(* An occurrence of a redex R : <m,{}> -> <n,Y> in a ground agent A is a
   decomposition  A = C o (R (x) id_Z) o D  (C = context, D = parameters).
   We search for it directly, by mapping R's nodes into A's nodes:

   PLACE conditions
   (P1) node v of R goes to a node of A with the same control, injectively;
   (P2) if v's parent in R is node u, then v's image is a child of u's image;
   (P3) all R nodes sitting directly in region r have images with the SAME
        parent in A; that agent place is "root r" of the match (where C's
        site for region r is).  A root must be a context place: it may not
        be matched itself nor lie below a matched node (so regions of R are
        disjoint and not nested in each other's parameters);
   (P4) for a matched node u, A's children of u's image are exactly the images
        of u's R-children plus "leftovers".  Leftovers are only allowed if u
        has sites in R; they are shared among those sites (all ways of
        splitting them are enumerated) and become the parameters;
   (P5) activity: every ancestor of a match root in A (and the root itself,
        if a node) must have an ACTIVE control.

   LINK conditions
   (L1) ports of matched nodes must link consistently: each R link maps to
        one A link;
   (L2) a closed edge of R must map to an edge of A whose points are ALL in
        the image -- nothing outside the redex may touch it;
   (L3) outer names of R may map to any A link (edge or name), and two R
        names may map to the same A link (the context can join them).

   Simplifications (honest list):
   - Redexes must have no inner names (parameters cannot be linked to the
     redex through inner names; they can still share outer names with it).
   - Every region of a redex must contain at least one node.  A site sitting
     directly in a redex region is matched with the EMPTY parameter (one
     valid choice out of many -- the rest of that place belongs to the
     context, so this loses no reactions).
   - Agents must be ground (no sites, no inner names).
   - Search is naive backtracking; fine for small models, exponential in the
     worst case.  Symmetric matches are all reported (no iso-checking). *)

type occurrence = {
  nmap   : int array;            (* redex node -> agent node                  *)
  roots  : place array;          (* redex region -> agent place (context hole) *)
  lmap   : (link * link) list;   (* redex link -> agent link                  *)
  params : int list array;       (* redex site -> agent nodes rooting param   *)
}

(* Agent children (as node lists) of each place. *)
let node_children a =
  let kids = Array.make (num_nodes a) [] and rkids = Array.make a.regions [] in
  Array.iteri (fun v p -> match p with
      | Root r -> rkids.(r) <- v :: rkids.(r)
      | Node u -> kids.(u) <- v :: kids.(u)) a.prnt;
  let kids = Array.map List.rev kids and rkids = Array.map List.rev rkids in
  function Root r -> rkids.(r) | Node v -> kids.(v)

(* Number of ports attached to each link. *)
let link_degree b l =
  Array.fold_left (fun n ps -> Array.fold_left (fun n l' -> if l' = l then n + 1 else n) n ps)
    0 b.ports

(* All ways of distributing [items] among [bins] (k^|items| of them). *)
let rec distribute items bins =
  match items with
  | [] -> [ List.map (fun s -> (s, [])) bins ]
  | x :: rest ->
    List.concat_map (fun assignment ->
        List.map (fun s ->
            List.map (fun (s', xs) -> if s' = s then (s', x :: xs) else (s', xs)) assignment)
          bins)
      (distribute rest bins)

(* Call [k occ] for every occurrence of redex [r] in agent [a]. *)
let iter_matches r a (k : occurrence -> unit) =
  if num_sites a <> 0 || a.inner <> [] then
    fail "matching: the agent must be ground, but has interface %s" (interface_str a);
  if r.inner <> [] then fail "matching: redexes with inner names are not supported";
  let kr = num_nodes r and ka = num_nodes a in
  let achild = node_children a in
  let rkids, rregion = children r in
  Array.iteri (fun reg cs ->
      if not (List.exists (function CN _ -> true | CS _ -> false) cs) then
        fail "matching: region %d of the redex contains no node (unsupported)" reg)
    rregion;
  (* order R's nodes parents-first, so (P2) can generate candidates *)
  let order =
    let acc = ref [] in
    let rec walk = function CS _ -> () | CN v -> acc := v :: !acc; List.iter walk rkids.(v) in
    Array.iter (List.iter walk) rregion;
    List.rev !acc in
  let nmap = Array.make kr (-1) and used = Array.make ka false in
  let roots = Array.make r.regions None in
  let lmap : (link, link) Hashtbl.t = Hashtbl.create 16 in
  let rec is_context_place = function      (* (P3) and (P5) for a root *)
    | Root _ -> true
    | Node v -> (not used.(v)) && a.ctrl.(v).active && is_context_place a.prnt.(v) in
  let finish () =
    let roots = Array.map Option.get roots in
    if Array.for_all is_context_place roots
    && Hashtbl.fold (fun rl al ok ->                  (* (L2) *)
        ok && (match rl with Edge _ -> link_degree a al = link_degree r rl | Name _ -> true))
      lmap true
    then begin
      (* (P4): leftovers of each matched node, and the sites they may go to *)
      let groups = ref [] and ok = ref true in
      Array.iteri (fun v w ->
          let leftovers = List.filter (fun c -> not used.(c)) (achild (Node w)) in
          let sites = List.filter_map (function CS s -> Some s | CN _ -> None) rkids.(v) in
          if sites = [] && leftovers <> [] then ok := false
          else if sites <> [] then groups := (leftovers, sites) :: !groups)
        nmap;
      if !ok then
        let rec product = function
          | [] -> [ [] ]
          | (items, bins) :: rest ->
            List.concat_map (fun d -> List.map (fun ds -> d @ ds) (product rest))
              (distribute items bins) in
        List.iter (fun assignment ->
            let params = Array.make (num_sites r) [] in
            List.iter (fun (s, xs) -> params.(s) <- List.rev xs) assignment;
            k { nmap = Array.copy nmap; roots; params;
                lmap = Hashtbl.fold (fun x y acc -> (x, y) :: acc) lmap [] })
          (product !groups)
    end in
  let rec go = function
    | [] -> finish ()
    | v :: rest ->
      let cv = r.ctrl.(v) in
      let candidates = match r.prnt.(v) with
        | Node u -> achild (Node nmap.(u))                       (* (P2) *)
        | Root reg -> (match roots.(reg) with
            | Some p -> achild p                                 (* (P3) *)
            | None -> List.init ka Fun.id) in
      List.iter (fun w ->
          let cw = a.ctrl.(w) in
          if not used.(w) && cw.name = cv.name && cw.arity = cv.arity then begin
            (* (L1): extend the link map consistently *)
            let added = ref [] and ok = ref true in
            Array.iteri (fun i rl ->
                if !ok then begin
                  let al = a.ports.(w).(i) in
                  match Hashtbl.find_opt lmap rl, rl, al with
                  | Some al', _, _ -> if al' <> al then ok := false
                  | None, Edge _, Name _ -> ok := false        (* (L2) *)
                  | None, _, _ -> Hashtbl.add lmap rl al; added := rl :: !added
                end) r.ports.(v);
            if !ok then begin
              let saved = match r.prnt.(v) with Root reg -> Some (reg, roots.(reg)) | Node _ -> None in
              (match saved with Some (reg, None) -> roots.(reg) <- Some a.prnt.(w) | _ -> ());
              nmap.(v) <- w; used.(w) <- true;
              go rest;
              used.(w) <- false; nmap.(v) <- -1;
              (match saved with Some (reg, old) -> roots.(reg) <- old | None -> ())
            end;
            List.iter (Hashtbl.remove lmap) !added
          end)
        candidates in
  go order

let all_matches r a =
  let acc = ref [] in
  iter_matches r a (fun m -> acc := m :: !acc);
  List.rev !acc

let first_match r a =
  let exception Found of occurrence in
  try iter_matches r a (fun m -> raise (Found m)); None with Found m -> Some m

let occurrence_str r m =
  let nodes = Array.to_list (Array.mapi (fun v w ->
      sprintf "%s(v%d)->v%d" r.ctrl.(v).name v w) m.nmap) in
  let links = List.filter_map (function
      | (Name y, al) -> Some (sprintf "%s->%s" y (link_str al))
      | (Edge e, al) -> Some (sprintf "edge %s->%s" (edge_name e) (link_str al)))
      (List.sort compare m.lmap) in
  let params = Array.to_list (Array.mapi (fun s ws ->
      sprintf "$%d={%s}" s (String.concat "," (List.map (sprintf "v%d") ws))) m.params) in
  String.concat " " nodes ^ "; links " ^ String.concat " " links
  ^ "; params " ^ String.concat " " params

(* ------------------------------------------------------------------------ *)
(* 7. Reaction rules and rewriting                                             *)
(* ------------------------------------------------------------------------ *)

(* A rule  R -> R'  with an instantiation map eta.  R' has the same outer
   face as R, and its site s receives a copy of the parameter that matched
   R's site eta.(s).  So eta may COPY a parameter (use it twice) or DISCARD
   one (never mention it).  Default eta is the identity. *)
type rule = { rname : string; redex : t; reactum : t; eta : int array }

let rule ?eta rname redex reactum =
  let eta = match eta with
    | Some e -> e
    | None ->
      if num_sites redex <> num_sites reactum then
        fail "rule %s: redex has %d sites, reactum %d; give an explicit ~eta"
          rname (num_sites redex) (num_sites reactum);
      Array.init (num_sites reactum) Fun.id in
  if redex.regions <> reactum.regions || redex.outer <> reactum.outer then
    fail "rule %s: redex %s and reactum %s must have the same outer face"
      rname (interface_str redex) (interface_str reactum);
  if redex.inner <> [] || reactum.inner <> [] then
    fail "rule %s: inner names in rules are not supported" rname;
  if Array.length eta <> num_sites reactum then
    fail "rule %s: eta has %d entries but the reactum has %d sites"
      rname (Array.length eta) (num_sites reactum);
  Array.iter (fun j -> if j < 0 || j >= num_sites redex then
                 fail "rule %s: eta refers to redex site %d, which does not exist" rname j) eta;
  { rname; redex; reactum; eta }

(* Rebuild the agent with the occurrence replaced by the instantiated
   reactum.  New node numbering: context nodes, then reactum nodes, then
   the parameter copies (one copy per reactum site, in site order). *)
let apply_rule rl m a =
  let r' = rl.reactum in
  let ka = num_nodes a and kr' = num_nodes r' in
  let achild = node_children a in
  let matched = Array.make ka false in
  Array.iter (fun w -> matched.(w) <- true) m.nmap;
  (* nodes of each parameter, parents before children; owner = param index *)
  let owner = Array.make ka (-1) in
  let param_nodes = Array.mapi (fun j roots ->
      let acc = ref [] in
      let rec walk w = owner.(w) <- j; acc := w :: !acc; List.iter walk (achild (Node w)) in
      List.iter walk roots; List.rev !acc) m.params in
  (* an edge is internal to parameter j if all its points are in j; such
     edges are duplicated for each copy of j *)
  let home = Array.make a.edges (-2) in   (* -2 unseen, j>=0 param, -1 mixed *)
  Array.iteri (fun w ps ->
      let h = if matched.(w) then -1 else owner.(w) in
      Array.iter (function
          | Edge e -> home.(e) <- (if home.(e) = -2 || home.(e) = h then h else -1)
          | Name _ -> ()) ps) a.ports;
  (* context nodes keep their relative order *)
  let ctx_idx = Array.make ka (-1) and nctx = ref 0 in
  Array.iteri (fun w _ ->
      if not matched.(w) && owner.(w) < 0 then (ctx_idx.(w) <- !nctx; incr nctx)) a.ctrl;
  let nctx = !nctx in
  let ncopies = Array.fold_left (fun n j -> n + List.length param_nodes.(j)) 0 rl.eta in
  let total = nctx + kr' + ncopies in
  let ctrl = Array.make total (control "?" 0) in   (* every slot is overwritten *)
  let prnt = Array.make total (Root 0) and ports = Array.make total [||] in
  (* links of the new bigraph, allocated on demand from symbolic keys *)
  let tbl = Hashtbl.create 16 and nedges = ref 0 in
  let link_of key = match key with
    | `Agent (Name y) -> Name y
    | _ -> (match Hashtbl.find_opt tbl key with
        | Some l -> l
        | None -> let l = Edge !nedges in incr nedges; Hashtbl.add tbl key l; l) in
  (* reserve the agent's own edges first, so surviving edges keep their
     numbers (and printed names) from one state to the next *)
  for e = 0 to a.edges - 1 do ignore (link_of (`Agent (Edge e))) done;
  let map_aplace = function       (* a match root is always a context place *)
    | Root r -> Root r
    | Node w -> Node ctx_idx.(w) in
  let map_rplace = function
    | Root reg -> map_aplace m.roots.(reg)
    | Node v -> Node (nctx + v) in
  (* 1. context *)
  Array.iteri (fun w i ->
      if i >= 0 then begin
        ctrl.(i) <- a.ctrl.(w);
        prnt.(i) <- map_aplace a.prnt.(w);
        ports.(i) <- Array.map (fun l -> link_of (`Agent l)) a.ports.(w)
      end) ctx_idx;
  (* 2. reactum: its outer names go where the redex's names were matched;
        a name idle in the redex gets a fresh edge (a valid context choice) *)
  Array.iteri (fun v c ->
      let i = nctx + v in
      ctrl.(i) <- c;
      prnt.(i) <- map_rplace r'.prnt.(v);
      ports.(i) <- Array.map (function
          | Edge e -> link_of (`Reactum e)
          | Name y -> (match List.assoc_opt (Name y) m.lmap with
              | Some al -> link_of (`Agent al)
              | None -> link_of (`Idle y))) r'.ports.(v)) r'.ctrl;
  (* 3. parameters, one copy per reactum site *)
  let next = ref (nctx + kr') in
  Array.iteri (fun s j ->
      let copy = Hashtbl.create 8 in
      List.iter (fun w ->
          let i = !next in incr next;
          Hashtbl.add copy w i;
          ctrl.(i) <- a.ctrl.(w);
          prnt.(i) <- (match a.prnt.(w) with
              | Node u when Hashtbl.mem copy u -> Node (Hashtbl.find copy u)
              | _ -> map_rplace r'.sprnt.(s));      (* a root of the parameter *)
          ports.(i) <- Array.map (function
              | Edge e when home.(e) = j -> link_of (`Param (s, e))
              | l -> link_of (`Agent l)) a.ports.(w))
        param_nodes.(j)) rl.eta;
  make { ctrl; prnt; ports; sprnt = [||]; regions = a.regions; inner = [];
         outer = a.outer; edges = !nedges }

(* One reaction step: try the rules in order, rewrite the first match. *)
let step rules a =
  List.find_map (fun rl ->
      match first_match rl.redex a with
      | Some m -> Some (rl, m, apply_rule rl m a)
      | None -> None) rules

(* Run until no rule applies (a fixed point) or [max_steps] steps. *)
let run ?(max_steps = 20) ?(verbose = true) rules a =
  let rec loop n a =
    if n >= max_steps then begin
      Printf.printf "  (stopped after %d steps)\n" n; a end
    else match step rules a with
      | None -> Printf.printf "  -- no rule applies: fixed point after %d step(s)\n" n; a
      | Some (rl, m, a') ->
        Printf.printf "  step %d  [%s]\n" (n + 1) rl.rname;
        if verbose then Printf.printf "          match: %s\n" (occurrence_str rl.redex m);
        Printf.printf "          %s\n" (to_string a');
        loop (n + 1) a' in
  loop 0 a

(* ------------------------------------------------------------------------ *)
(* 8. Demo                                                                      *)
(* ------------------------------------------------------------------------ *)

let section title =
  Printf.printf "\n%s\n%s\n" title (String.make (String.length title) '=')

let try_show label f =
  match f () with
  | b -> print_bigraph label b
  | exception Bigraph_error msg -> Printf.printf "%s : rejected -- %s\n" label msg

let () =
  (* ---- Signature of Milner's "built environment" example ---- *)
  let building = control "Building" 0 in
  let room     = control "Room" 0 in
  let agent    = control ~atomic:true "Agent" 1 in
  let computer = control ~atomic:true "Computer" 1 in

  section "1. Signature";
  List.iter (fun c ->
      Printf.printf "  %-9s arity %d%s%s\n" c.name c.arity
        (if c.active then "  active" else "  passive")
        (if c.atomic then ", atomic" else ""))
    [ building; room; agent; computer ];

  section "2. Elementary bigraphs";
  print_bigraph "ion Room" (ion room []);
  print_bigraph "atom Agent{a}" (atom agent [ "a" ]);
  print_bigraph "merge 2" (merge 2);
  print_bigraph "closure /x" (closure "x");
  print_bigraph "substitution y/{a,b}" (subst [ ("y", [ "a"; "b" ]) ]);
  print_bigraph "id <1,{a}>" (id 1 [ "a" ]);

  section "3. Composition, tensor and friends";
  (* A context with two holes: a building with two empty rooms. *)
  let ctx = ion building [] ^. (ion room [] ^. site <|> ion room [] ^. site) in
  print_bigraph "G = context" ctx;
  (* Two regions of contents, sharing the name a. *)
  let contents = (atom agent [ "a" ] <|> atom computer [ "a" ]) <*> atom computer [ "b" ] in
  print_bigraph "F = contents (tensor of two regions)" contents;
  try_show "G o F (names do not match)" (fun () -> compose ctx contents);
  let g = ctx <*> id 0 [ "a"; "b" ] in
  print_bigraph "G (x) id_{a,b}" g;
  let gf = compose g contents in
  print_bigraph "(G (x) id_{a,b}) o F" gf;
  print_string (describe gf);
  try_show "Agent{a} (x) Agent{a}" (fun () -> atom agent [ "a" ] <*> atom agent [ "a" ]);
  try_show "Agent{a} || Agent{a}" (fun () -> atom agent [ "a" ] <||> atom agent [ "a" ]);
  try_show "Agent{a} | Agent{a}" (fun () -> atom agent [ "a" ] <|> atom agent [ "a" ]);
  try_show "close b" (fun () -> close "b" gf);
  try_show "rename a->wifi, b->wifi" (fun () -> rename [ ("a", "wifi"); ("b", "wifi") ] gf);
  try_show "nest into an atom" (fun () -> nest (ion agent [ "a" ]) site);

  section "4. Reaction rules for the building";
  (* An agent standing in a place next to a room may walk into the room. *)
  let enter = rule "enter"
      (atom agent [ "x" ] <|> ion room [] ^. site)
      (ion room [] ^. (atom agent [ "x" ] <|> site)) in
  (* An agent whose port is private (closed edge: nobody else on it) may
     connect to a computer in the same room. *)
  let connect = rule "connect"
      (ion room [] ^. (close "x" (atom agent [ "x" ]) <|> atom computer [ "y" ] <|> site))
      (ion room [] ^. (atom agent [ "y" ] <|> atom computer [ "y" ] <|> site)) in
  (* An agent leaves a room (dropping whatever connection it had). *)
  let leave = rule "leave"
      (ion room [] ^. (atom agent [ "y" ] <|> site))
      (close "z" (atom agent [ "z" ]) <|> ion room [] ^. site <||> idle [ "y" ]) in
  List.iter (fun rl ->
      Printf.printf "  %-8s %s\n      --> %s\n" rl.rname (to_string rl.redex) (to_string rl.reactum))
    [ enter; connect; leave ];

  let state0 =
    ion building []
    ^. (close "p" (atom agent [ "p" ])
        <|> close "q" (atom agent [ "q" ])
        <|> ion room [] ^. atom computer [ "lan" ]
        <|> ion room [] ^. one) in
  section "5. Initial state";
  print_bigraph "state0" state0;
  print_string (describe state0);

  Printf.printf "\nAll occurrences of the 'enter' redex in state0:\n";
  List.iter (fun m -> Printf.printf "  %s\n" (occurrence_str enter.redex m))
    (all_matches enter.redex state0);

  section "6. Running {enter, connect} to a fixed point";
  let state1 = run [ enter; connect ] state0 in

  section "7. One agent leaves";
  let state2 = match step [ leave ] state1 with
    | Some (_, m, s) ->
      Printf.printf "  match: %s\n" (occurrence_str leave.redex m);
      print_bigraph "state2" s; s
    | None -> print_endline "  no agent can leave"; state1 in
  print_string (describe state2);

  (* ---- A CCS-style example: sums, prefixes, replication ---- *)
  section "8. CCS in bigraphs: copying and discarding parameters";
  let sum  = control "Sum" 0 in                       (* active: a choice *)
  let send = control ~active:false "Send" 1 in        (* a!.P  (guarded)  *)
  let recv = control ~active:false "Recv" 1 in        (* a?.P  (guarded)  *)
  let rep  = control ~active:false "Rep" 0 in         (* !P               *)
  let fin  = control ~atomic:true "Done" 0 in
  (* Communication: (a!.P0 + P1) | (a?.P2 + P3)  -->  P0 | P2
     eta = [0; 2] keeps parameters 0 and 2 and DISCARDS 1 and 3. *)
  let react = rule "react" ~eta:[| 0; 2 |]
      (ion sum [] ^. (ion send [ "a" ] ^. site <|> site)
       <|> ion sum [] ^. (ion recv [ "a" ] ^. site <|> site))
      (merge 2 <||> idle [ "a" ]) in
  (* Replication: !P --> P | !P.   eta = [0; 0] COPIES parameter 0. *)
  let unfold = rule "unfold" ~eta:[| 0; 0 |]
      (ion rep [] ^. site)
      (site <|> ion rep [] ^. site) in
  List.iter (fun rl ->
      Printf.printf "  %-8s %s\n      --> %s   eta=[%s]\n" rl.rname (to_string rl.redex)
        (to_string rl.reactum)
        (String.concat ";" (Array.to_list (Array.map string_of_int rl.eta))))
    [ react; unfold ];
  (* A replicated server answering requests, and two clients; the first
     client could alternatively take a "cancel" message (discarded later). *)
  let server =
    ion rep [] ^. ion sum [] ^. ion recv [ "req" ] ^. ion sum [] ^. ion send [ "resp" ] ^. one in
  let client =
    ion sum [] ^. ion send [ "req" ] ^. ion sum [] ^. ion recv [ "resp" ] ^. atom fin [] in
  let client' =
    ion sum [] ^. (ion send [ "req" ] ^. ion sum [] ^. ion recv [ "resp" ] ^. atom fin []
                   <|> ion recv [ "cancel" ] ^. one) in
  let sys = server <|> client' <|> client in
  print_bigraph "system" sys;
  Printf.printf "  (react cannot fire yet: the server sits under passive Rep)\n";
  let _final = run ~max_steps:8 ~verbose:false [ react; unfold ] sys in
  print_endline "\nDone."
