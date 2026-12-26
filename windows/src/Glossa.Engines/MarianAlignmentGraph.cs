using System.Security.Cryptography;
using System.Text;
using Microsoft.ML.OnnxRuntime;

namespace Glossa.Engines;

internal static class MarianAlignmentGraph
{
    private const string Early = "/model/decoder/layers.1/encoder_attn/Softmax_output_0";
    private const string Late = "/model/decoder/layers.3/encoder_attn/Softmax_output_0";
    internal static readonly string[] Outputs = ["logits", Early, Late];

    // WHY: These tensor names, head order and protobuf layout belong to one exact
    // export. A model update must opt in after its alignments have been measured.
    private const string DecoderSha256 = "2c66a3981099b40edbb3a0d65e015d05964d42fecb9780f8422776eff5939112";

    internal static InferenceSession? TryOpen(string path, SessionOptions options)
    {
        try
        {
            var model = WithAttentionOutputs(path);
            return model is null ? null : new InferenceSession(model, options);
        }
        catch (Exception ex) when (ex is OnnxRuntimeException or IOException)
        {
            // WHY: A runtime that cannot expose the extra outputs can still
            // translate with the original file and dictionary alignments.
            return null;
        }
    }

    private static byte[]? WithAttentionOutputs(string path)
    {
        // WHY: ORT can fetch only declared graph outputs. Expose two existing
        // tensors in memory without changing the installed model or its operators.
        using var file = File.OpenRead(path);
        if (file.Length != 59_842_102) return null;

        using var declarations = new MemoryStream();
        using var field = new BinaryWriter(declarations, Encoding.UTF8);
        foreach (var name in new[] { Early, Late })
        {
            // WHY: Each GraphProto.output (12) needs the existing tensor name
            // and a float[?, ?, ?] type so batch and sequence sizes stay dynamic.
            ReadOnlySpan<byte> type = [18, 12, 10, 10, 8, 1, 18, 6, 10, 0, 10, 0, 10, 0];
            field.Write((byte)0x62);
            field.Write7BitEncodedInt(2 + name.Length + type.Length);
            field.Write((byte)0x0a);
            field.Write(name);
            field.Write(type);
        }

        var extra = (int)declarations.Length;
        int length = (int)file.Length;
        var bytes = GC.AllocateUninitializedArray<byte>(length + extra);
        file.ReadExactly(bytes.AsSpan(0, length));
        if (!SHA256.HashData(bytes.AsSpan(0, length)).AsSpan().SequenceEqual(Convert.FromHexString(DecoderSha256)))
            return null;

        // WHY: Lengths on both sides of this edit fit in the same four-byte
        // varint. Keep the trailing opset declarations outside ModelProto.graph.
        using var buffer = new MemoryStream(bytes);
        using var reader = new BinaryReader(buffer, Encoding.UTF8, leaveOpen: true);
        using var writer = new BinaryWriter(buffer, Encoding.UTF8);
        buffer.Position = 24;
        if (reader.ReadByte() != 0x3a) return null;
        long prefix = buffer.Position;
        int graphSize = reader.Read7BitEncodedInt();
        long start = buffer.Position;
        buffer.Position = prefix;
        writer.Write7BitEncodedInt(graphSize + extra);
        if (buffer.Position != start) return null;
        int end = (int)start + graphSize;
        bytes.AsSpan(end, length - end).CopyTo(bytes.AsSpan(end + extra));
        declarations.GetBuffer().AsSpan(0, extra).CopyTo(bytes.AsSpan(end));
        return bytes;
    }
}
