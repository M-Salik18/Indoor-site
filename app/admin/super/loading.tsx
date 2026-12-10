export default function Loading() {
  return (
    <div className="min-h-screen bg-slate-950 flex items-center justify-center p-6 text-slate-400 text-xs">
      <div className="flex items-center gap-2">
        <div className="w-4 h-4 border-2 border-purple-500 border-t-transparent rounded-full animate-spin" />
        <span>Loading live platform dashboard...</span>
      </div>
    </div>
  );
}
