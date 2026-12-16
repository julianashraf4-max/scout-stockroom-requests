import { useQuery, useQueryClient } from "@tanstack/react-query";
import { useState } from "react";
import { toast } from "sonner";
import { supabase } from "@/integrations/supabase/client";
import { usePrefs } from "@/lib/prefs";
import type { Key } from "@/lib/i18n";
import { bookingOverdue } from "@/lib/booking";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";

export function OverviewTab({ staff }: { staff: boolean }) {
  const { t, lang } = usePrefs();
  const qc = useQueryClient();
  const [note, setNote] = useState("");
  const q = useQuery({
    queryKey: ["overview"],
    queryFn: async () => {
      const [items, products, reqs, orders, notes] = await Promise.all([
        supabase.from("items").select("quantity, image_url"),
        supabase.from("products").select("id"),
        supabase.from("requests").select("status, due_at"),
        supabase.from("purchase_orders").select("status"),
        staff ? supabase.from("administrative_notes").select("*").order("created_at", { ascending: false }).limit(5) : Promise.resolve({ data: [] }),
      ]);
      return { items: items.data ?? [], products: products.data ?? [], reqs: reqs.data ?? [], orders: orders.data ?? [], notes: notes.data ?? [] };
    },
  });
  if (!q.data) return <p className="py-6 text-center text-muted-foreground">{t("loading")}</p>;
  const d = q.data;
  const cards: [Key, number][] = [
    ["inventoryTotal", d.items.reduce((s, i) => s + i.quantity, 0)],
    ["homeShopCount", d.products.length],
    ["pending", d.reqs.filter((r) => r.status === "pending").length],
    ["newOrders", d.orders.filter((o) => o.status === "pending").length],
  ];
  const operationalStats: [Key, number][] = [
    ["outstanding", d.reqs.filter((r) => r.status === "picked_up").length],
    ["overdue", d.reqs.filter((r) => bookingOverdue(r.status, r.due_at)).length],
  ];
  async function addNote(e: React.FormEvent) {
    e.preventDefault(); if (!note.trim()) return;
    const { error } = await supabase.from("administrative_notes").insert({ note: note.trim() });
    if (error) { toast.error(error.message); return; }
    setNote(""); toast.success(t("saved")); qc.invalidateQueries({ queryKey: ["overview"] });
  }
  return (
    <div className="mt-4 space-y-5">
      <div className="grid grid-cols-2 gap-3">
        {cards.map(([k, v]) => (
          <div key={k} className="rounded-xl border bg-card p-4 shadow-soft">
            <p className="font-display text-2xl font-bold text-primary">{v}</p>
            <p className="mt-1 text-sm text-muted-foreground">{t(k)}</p>
          </div>
        ))}
      </div>
      <div className="grid grid-cols-2 gap-2">
        {operationalStats.map(([k, v]) => (
          <div key={k} className="flex items-center justify-between gap-2 rounded-lg bg-muted/60 px-3 py-2 text-sm">
            <span className="text-muted-foreground">{t(k)}</span>
            <span className="font-bold">{v}</span>
          </div>
        ))}
      </div>
      {staff && (
        <section>
          <h2 className="mb-3 font-display text-lg font-bold">{t("administrativeNotes")}</h2>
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
