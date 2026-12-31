using System;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.Linq.Expressions;
using System.Reflection;
using System.Runtime.InteropServices.WindowsRuntime;

namespace AirDrum {
    public sealed class Notice {
        public readonly object Args;
        public readonly double Time;
        internal Notice(object args) { Args = args; Time = Clock.Milliseconds; }
    }

    public static class Clock {
        private static readonly Stopwatch Timer = Stopwatch.StartNew();
        public static double Milliseconds { get { return Timer.Elapsed.TotalMilliseconds; } }
    }

    public sealed class WinRtEvent : IDisposable {
        private readonly Action unsubscribe;
        public readonly ConcurrentQueue<Notice> Queue = new ConcurrentQueue<Notice>();

        public WinRtEvent(object target, Type type, string name) {
            EventInfo info = type.GetEvent(name);
            if (info == null) throw new InvalidOperationException("Event not found: " + name);
            Type handler = info.EventHandlerType;
            MethodInfo invoke = handler.GetMethod("Invoke");
            ParameterInfo[] parameters = invoke.GetParameters();
            ParameterExpression sender = Expression.Parameter(parameters[0].ParameterType, "sender");
            ParameterExpression args = Expression.Parameter(parameters[1].ParameterType, "args");
            MethodInfo receive = typeof(WinRtEvent).GetMethod("Receive", BindingFlags.NonPublic | BindingFlags.Instance);
            Delegate callback = Expression.Lambda(handler,
                Expression.Call(Expression.Constant(this), receive, Expression.Convert(args, typeof(object))),
                sender, args).Compile();

            MethodInfo add = info.GetAddMethod();
            MethodInfo remove = info.GetRemoveMethod();
            if (add.ReturnType == typeof(EventRegistrationToken)) {
                EventRegistrationToken token = (EventRegistrationToken)add.Invoke(target, new object[] { callback });
                unsubscribe = delegate { remove.Invoke(target, new object[] { token }); };
            } else {
                info.AddEventHandler(target, callback);
                unsubscribe = delegate { info.RemoveEventHandler(target, callback); };
            }
        }

        private void Receive(object args) {
            Queue.Enqueue(new Notice(args));
        }

        public void Dispose() { unsubscribe(); }
    }
}
