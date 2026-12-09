import { useQuery, useQueryClient } from "@tanstack/react-query";
import { useState } from "react";
import { toast } from "sonner";
import { supabase } from "@/integrations/supabase/client";
import { usePrefs } from "@/lib/prefs";
import type { Key } from "@/lib/i18n";
import { bookingOverdue } from "@/lib/booking";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";

const statuses = ["pending", "approved", "rejected", "picked_up", "returned", "cancelled"] as const;

export function OverviewTab({ staff }: { staff: boolean }) {
  const { t, lang } = usePrefs();
  const qc = useQueryClient();
  const [note, setNote] = useState("");
  const q = useQuery({
    queryKey: ["overview"],
    queryFn: async () => {
      const [items, products, reqs, orders, users, shifts, notes] = await Promise.all([
        supabase.from("items").select("quantity, image_url"),
        supabase.from("products").select("stock, image_url"),
        supabase.from("requests").select("status, due_at"),
        supabase.from("purchase_orders").select("status"),
        staff ? supabase.from("profiles").select("id", { count: "exact", head: true }) : Promise.resolve({ count: null }),
        supabase.from("duty_shifts").select("id", { count: "exact", head: true }),
        staff ? supabase.from("administrative_notes").select("*").order("created_at", { ascending: false }).limit(10) : Promise.resolve({ data: [] }),
      ]);
      return { items: items.data ?? [], products: products.data ?? [], reqs: reqs.data ?? [], orders: orders.data ?? [], users: users.count, shifts: shifts.count ?? 0, notes: notes.data ?? [] };
    },
  });
  if (!q.data) return <p className="py-6 text-center text-muted-foreground">{t("loading")}</p>;
  const d = q.data;
  const imgs = d.items.filter((i) => i.image_url).length + d.products.filter((p) => p.image_url).length;
  const cards: [Key, number | string][] = [
    ["homeStoreCount", d.items.length],
    ["inventoryTotal", d.items.reduce((s, i) => s + i.quantity, 0)],
    ["homeShopCount", d.products.length],
    ["stock", d.products.reduce((s, p) => s + p.stock, 0)],
    ["newOrders", d.orders.filter((o) => o.status === "pending").length],
    ["outstanding", d.reqs.filter((r) => r.status === "picked_up").length],
    ["overdue", d.reqs.filter((r) => bookingOverdue(r.status, r.due_at)).length],
    ["shiftsCount", d.shifts],
    ...(staff ? ([["usersCount", d.users ?? 0], ["imageCount", imgs]] as [Key, number][]) : []),
  ];
  async function addNote(e: React.FormEvent) {
    e.preventDefault(); if (!note.trim()) return;
    const { error } = await supabase.from("administrative_notes").insert({ note: note.trim() });
    if (error) { toast.error(error.message); return; }
    setNote(""); toast.success(t("saved")); qc.invalidateQueries({ queryKey: ["overview"] });
  }
  return (
    <div className="mt-4 space-y-6">
      <div className="grid grid-cols-2 gap-3 md:grid-cols-4">
        {cards.map(([k, v]) => (
          <div key={k} className="rounded-2xl border bg-card p-4 text-center shadow-soft">
            <p className="font-display text-3xl font-bold text-primary">{v}</p>
            <p className="mt-1 text-sm text-muted-foreground">{t(k)}</p>
          </div>
        ))}
      </div>
      <section>
        <h2 className="mb-3 font-display text-xl font-bold">{t("reservationStatus")}</h2>
        <div className="grid grid-cols-2 gap-3 sm:grid-cols-3 md:grid-cols-6">
          {statuses.map((s) => (
            <div key={s} className="rounded-xl border bg-card p-3 text-center">
              <p className="font-display text-2xl font-bold">{d.reqs.filter((r) => r.status === s).length}</p>
              <p className="text-xs text-muted-foreground">{t(s)}</p>
            </div>
          ))}
        </div>
      </section>
      {staff && (
        <section>
          <h2 className="mb-3 font-display text-xl font-bold">{t("administrativeNotes")}</h2>
          <form onSubmit={addNote} className="mb-3 flex gap-2">
            <Input value={note} onChange={(e) => setNote(e.target.value)} placeholder={t("addNote")} />
            <Button type="submit">{t("addNote")}</Button>
          </form>
          <div className="space-y-2">
            {d.notes.map((n) => (
              <div key={n.id} className="rounded-xl border bg-card p-3">
                <p>{n.note}</p>
                <p className="text-xs text-muted-foreground">{new Date(n.created_at).toLocaleString(lang === "ar" ? "ar-EG" : "en-GB")}</p>
              </div>
            ))}
          </div>
        </section>
      )}
    </div>
  );
}
