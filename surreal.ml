(* Conway's surreal numbers in OCaml.
 *
 * A (short) surreal number is represented by its sign expansion: a finite
 * list of signs, where [] is 0, [+] is 1, [-] is -1, [+-] is 1/2, and so
 * on.  The birthday of a number is the length of its expansion: numbers
 * born on day n are exactly the expansions of length n.
 *
 * Everything else follows Conway's definitions in "On Numbers and Games":
 *
 *   - The left options of x are the truncations of x just before each '+';
 *     the right options are the truncations just before each '-'.  (So the
 *     canonical cut of 3/4 = [+-+] is {0, 1/2 | 1}.)
 *   - x <= y iff no left option of x is >= y and no right option of y
 *     is <= x.
 *   - x + y = { Lx + y, x + Ly | Rx + y, x + Ry }, simplified to the
 *     simplest (earliest-born) number in the cut.
 *   - x * y = { xl*y + x*yl - xl*yl,  xr*y + x*yr - xr*yr
 *             | xl*y + x*yr - xl*yr,  xr*y + x*yl - xr*yl },
 *     likewise simplified.
 *
 * Only short surreals (dyadic rationals) are computed exactly; reals,
 * omega and infinitesimals would need infinite expansions.  A short
 * games coda at the end shows outcome classes and * + * = 0.
 *
 * Build and run:  ocamlc -o surreal surreal.ml && ./surreal
 *)

(* ------------------------------------------------------------------ *)
(* Sign expansions                                                     *)
(* ------------------------------------------------------------------ *)

type sign = Plus | Minus
type t = sign list (* sign expansion; [] = 0 *)

let birthday (x : t) = List.length x

let flip = function Plus -> Minus | Minus -> Plus
let neg (x : t) = List.map flip x

let string_of_sign = function Plus -> "+" | Minus -> "-"
let string_of_t x =
  if x = [] then "(empty)"
  else String.concat "" (List.map string_of_sign x)

(* Truncations: for each position, the prefix before it and the sign there. *)
let truncations (x : t) : (t * sign) list =
  let rec go pre = function
    | [] -> []
    | s :: rest -> (pre, s) :: go (pre @ [ s ]) rest
  in
  go [] x

let options_memo : (t, t list * t list) Hashtbl.t = Hashtbl.create 4096

let options x =
  match Hashtbl.find_opt options_memo x with
  | Some p -> p
  | None ->
      let ts = truncations x in
      let l =
        List.filter_map (fun (pre, s) -> if s = Plus then Some pre else None) ts
      in
      let r =
        List.filter_map (fun (pre, s) -> if s = Minus then Some pre else None) ts
      in
      Hashtbl.add options_memo x (l, r);
      (l, r)

let left_options x = fst (options x)
let right_options x = snd (options x)

(* ------------------------------------------------------------------ *)
(* Order, by Conway's recursive definition (memoised)                  *)
(* ------------------------------------------------------------------ *)

let le_memo : (t * t, bool) Hashtbl.t = Hashtbl.create 4096

let rec le (x : t) (y : t) : bool =
  match Hashtbl.find_opt le_memo (x, y) with
  | Some b -> b
  | None ->
      let b =
        List.for_all (fun xl -> not (le y xl)) (left_options x)
        && List.for_all (fun yr -> not (le yr x)) (right_options y)
      in
      Hashtbl.add le_memo (x, y) b;
      b

let lt x y = le x y && not (le y x)
let eq x y = le x y && le y x

(* The simplest (earliest-born) number strictly between all of [l] and
   all of [r]: walk down the sign tree from 0, going + while the
   candidate is still <= the greatest left option, - while it is
   still >= the least right option.  Only the extremes of the cut
   matter, so the walk (and its memo) work with those alone. *)
let simplest_memo : (t option * t option, t) Hashtbl.t = Hashtbl.create 4096

let simplest (l : t list) (r : t list) : t =
  let lmax =
    List.fold_left
      (fun acc a -> match acc with None -> Some a
                    | Some m -> Some (if lt m a then a else m))
      None l
  in
  let rmin =
    List.fold_left
      (fun acc b -> match acc with None -> Some b
                    | Some m -> Some (if lt b m then b else m))
      None r
  in
  match Hashtbl.find_opt simplest_memo (lmax, rmin) with
  | Some z -> z
  | None ->
      let rec walk fuel c =
        if fuel <= 0 then failwith "simplest: cut did not resolve"
        else if
          (match lmax with None -> true | Some a -> lt a c)
          && (match rmin with None -> true | Some b -> lt c b)
        then c
        else if (match lmax with None -> false | Some a -> le c a)
        then walk (fuel - 1) (c @ [ Plus ])
        else walk (fuel - 1) (c @ [ Minus ])
      in
      let z = walk 200 [] in
      Hashtbl.add simplest_memo (lmax, rmin) z;
      z

(* ------------------------------------------------------------------ *)
(* Arithmetic (memoised)                                               *)
(* ------------------------------------------------------------------ *)

let add_memo : (t * t, t) Hashtbl.t = Hashtbl.create 4096
let mul_memo : (t * t, t) Hashtbl.t = Hashtbl.create 4096

let rec add (x : t) (y : t) : t =
  match Hashtbl.find_opt add_memo (x, y) with
  | Some z -> z
  | None ->
      let l =
        List.map (fun xl -> add xl y) (left_options x)
        @ List.map (fun yl -> add x yl) (left_options y)
      in
      let r =
        List.map (fun xr -> add xr y) (right_options x)
        @ List.map (fun yr -> add x yr) (right_options y)
      in
      let z = simplest l r in
      Hashtbl.add add_memo (x, y) z;
      z

let sub x y = add x (neg y)

let rec mul (x : t) (y : t) : t =
  match Hashtbl.find_opt mul_memo (x, y) with
  | Some z -> z
  | None ->
      let lx = left_options x and rx = right_options x in
      let ly = left_options y and ry = right_options y in
      let term a b = sub (add (mul a y) (mul x b)) (mul a b) in
      let pairs xs ys =
        List.concat_map (fun a -> List.map (fun b -> term a b) ys) xs
      in
      let l = pairs lx ly @ pairs rx ry in
      let r = pairs lx ry @ pairs rx ly in
      let z = simplest l r in
      Hashtbl.add mul_memo (x, y) z;
      z

(* ------------------------------------------------------------------ *)
(* Generation by birthday                                              *)
(* ------------------------------------------------------------------ *)

let rec expansions_of_length n =
  if n = 0 then [ [] ]
  else
    List.concat_map
      (fun x -> [ x @ [ Plus ]; x @ [ Minus ] ])
      (expansions_of_length (n - 1))

let born_by day =
  let rec go d acc =
    if d > day then acc else go (d + 1) (acc @ expansions_of_length d)
  in
  go 0 []

(* ------------------------------------------------------------------ *)
(* Dyadic value oracle (independent check, NOT used by the arithmetic) *)
(*                                                                     *)
(* value(x) is the midpoint of its cut: max left value and min right  *)
(* value, with an open side meaning "one more than the bound".        *)
(* Values are scaled by 2^12 so all arithmetic stays in integers.     *)
(* ------------------------------------------------------------------ *)

let scale = 4096 (* 2^12 *)
let value_memo : (t, int) Hashtbl.t = Hashtbl.create 1024

let rec value (x : t) : int =
  match Hashtbl.find_opt value_memo x with
  | Some v -> v
  | None ->
      let lo =
        List.fold_left
          (fun acc a -> match acc with None -> Some (value a)
                        | Some m -> Some (max m (value a)))
          None (left_options x)
      in
      let hi =
        List.fold_left
          (fun acc b -> match acc with None -> Some (value b)
                        | Some m -> Some (min m (value b)))
          None (right_options x)
      in
      let v =
        match (lo, hi) with
        | None, None -> 0
        | Some l, None -> l + scale
        | None, Some h -> h - scale
        | Some l, Some h -> (l + h) / 2
      in
      Hashtbl.add value_memo x v;
      v

let rec gcd a b = if b = 0 then a else gcd b (a mod b)

let string_of_value x =
  let v = value x in
  let g = gcd (abs v) scale in
  let n = v / g and d = scale / g in
  if d = 1 then string_of_int n else Printf.sprintf "%d/%d" n d

let describe x =
  Printf.sprintf "%-8s = %-6s (born day %d)" (string_of_t x)
    (string_of_value x) (birthday x)

(* ------------------------------------------------------------------ *)
(* Games coda: outcome classes                                         *)
(* ------------------------------------------------------------------ *)

type game = { gl : game list; gr : game list }

let zero_game = { gl = []; gr = [] }
let one_game = { gl = [ zero_game ]; gr = [] }
let half_game = { gl = [ zero_game ]; gr = [ one_game ] }
let star = { gl = [ zero_game ]; gr = [ zero_game ] } (* {0|0} *)

let rec neg_game g =
  { gl = List.map neg_game g.gr; gr = List.map neg_game g.gl }

let rec add_game g h =
  {
    gl =
      List.map (fun l -> add_game l h) g.gl
      @ List.map (fun l -> add_game g l) h.gl;
    gr =
      List.map (fun r -> add_game r h) g.gr
      @ List.map (fun r -> add_game g r) h.gr;
  }

let sub_game g h = add_game g (neg_game h)

(* Left wins when Left moves first / when Right moves first.
   lwin_first: Left moves to some l, then Right to move at l, so Left
   needs lwin_second l.  lwin_second: Right moves to some r (if Right
   has no move, Left has already won), then Left to move at r. *)
let rec lwin_first g = List.exists (fun l -> lwin_second l) g.gl
and lwin_second g = List.for_all (fun r -> lwin_first r) g.gr

let outcome g =
  match (lwin_first g, lwin_second g) with
  | true, true -> "L (Left wins whoever starts)"
  | false, false -> "R (Right wins whoever starts)"
  | true, false -> "N (next player wins -- fuzzy with 0)"
  | false, true -> "P (previous player wins -- equal to 0)"

(* ------------------------------------------------------------------ *)
(* Demonstration and verification                                      *)
(* ------------------------------------------------------------------ *)

let check name ok =
  Printf.printf "  [%s] %s\n%!" (if ok then "PASS" else "FAIL") name;
  if not ok then exit 1

let () =
  Printf.printf "Conway's surreal numbers -- OCaml implementation\n";
  Printf.printf "================================================\n\n";

  Printf.printf "1. Numbers born by day (sign expansion = value)\n";
  for day = 0 to 3 do
    let nums =
      List.sort (fun a b -> compare (value a) (value b))
        (expansions_of_length day)
    in
    Printf.printf "  day %d: %s\n" day
      (String.concat ", "
         (List.map
            (fun x -> Printf.sprintf "%s=%s" (string_of_t x) (string_of_value x))
            nums))
  done;
  Printf.printf "\n";

  Printf.printf "2. Worked examples\n";
  let zero = [] and one = [ Plus ] and two = [ Plus; Plus ] in
  let half = [ Plus; Minus ] and three_quarters = [ Plus; Minus; Plus ] in
  Printf.printf "  %s\n" (describe three_quarters);
  Printf.printf "    its cut is {0, 1/2 | 1}: left options [%s], right [%s]\n"
    (String.concat ", " (List.map string_of_value (left_options three_quarters)))
    (String.concat ", " (List.map string_of_value (right_options three_quarters)));
  Printf.printf "  simplest number in {0 | 2} is %s\n"
    (string_of_value (simplest [ zero ] [ two ]));
  let raw_l =
    List.map (fun xl -> add xl three_quarters) (left_options half)
    @ List.map (fun yl -> add half yl) (left_options three_quarters)
  in
  let raw_r =
    List.map (fun xr -> add xr three_quarters) (right_options half)
    @ List.map (fun yr -> add half yr) (right_options three_quarters)
  in
  Printf.printf "  1/2 + 3/4: raw cut {%s | %s} simplifies to %s\n"
    (String.concat ", " (List.map string_of_value raw_l))
    (String.concat ", " (List.map string_of_value raw_r))
    (string_of_value (add half three_quarters));
  Printf.printf "  (3/4) * (3/4) = %s,  1/2 - 3/4 = %s,  -(3/4) = %s\n\n"
    (string_of_value (mul three_quarters three_quarters))
    (string_of_value (sub half three_quarters))
    (string_of_t (neg three_quarters));

  Printf.printf "3. Verification against dyadic arithmetic (days 0..6)\n";
  let all = born_by 6 in
  let n = List.length all in
  Printf.printf "  %d numbers born by day 6\n" n;
  check "count is 127" (n = 127);
  check "every number is the simplest in its own cut"
    (List.for_all
       (fun x -> eq (simplest (left_options x) (right_options x)) x)
       all);
  let pairs = List.concat_map (fun x -> List.map (fun y -> (x, y)) all) all in
  Printf.printf "  %d ordered pairs\n" (List.length pairs);
  check "recursive <= agrees with dyadic value order on all pairs"
    (List.for_all (fun (x, y) -> le x y = (value x <= value y)) pairs);
  check "addition matches dyadic addition on all pairs"
    (List.for_all
       (fun (x, y) -> value (add x y) = value x + value y)
       pairs);
  (* Conway multiplication is the expensive operation: its recursion
     ranges over option-pairs of intermediate results, and the
     reachable set of (x, y) subproblems grows fast with birthday.
     Exhaustive checking is therefore done to day 4 (31 numbers,
     961 pairs), plus every pair with one operand born by day 3 and
     the other by day 6.  Addition and order above are exhaustive
     to day 6. *)
  let all4 = born_by 4 in
  let all3 = born_by 3 in
  let pairs4 =
    List.concat_map (fun x -> List.map (fun y -> (x, y)) all4) all4
  in
  let mixed =
    List.concat_map (fun x -> List.map (fun y -> (x, y)) all) all3
    @ List.concat_map (fun y -> List.map (fun x -> (x, y)) all) all3
  in
  Printf.printf
    "  multiplication checked on %d exhaustive pairs (days 0..4) plus %d mixed pairs (day<=3 x day<=6)\n%!"
    (List.length pairs4) (List.length mixed);
  check "multiplication matches dyadic multiplication on all those pairs"
    (List.for_all
       (fun (x, y) -> value (mul x y) * scale = value x * value y)
       (pairs4 @ mixed));
  check "x + (-x) = 0 and x * 1 = x for all x"
    (List.for_all
       (fun x -> eq (add x (neg x)) zero && eq (mul x one) x)
       all);
  Printf.printf "\n";

  Printf.printf "4. Games coda\n";
  Printf.printf "  outcome of 1 = {0|}      : %s\n" (outcome one_game);
  Printf.printf "  outcome of * = {0|0}     : %s\n" (outcome star);
  Printf.printf "  outcome of * + *         : %s\n"
    (outcome (add_game star star));
  Printf.printf "  outcome of 1/2 + 1/2 - 1 : %s\n"
    (outcome (sub_game (add_game half_game half_game) one_game));
  Printf.printf "\nAll checks passed.\n"
