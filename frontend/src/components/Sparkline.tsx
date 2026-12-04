interface Sample {
  t: number;
  blue: number;
  green: number;
}

interface SparklineProps {
  samples: Sample[];
}

const WIDTH = 320;
const HEIGHT = 64;
const PADDING = 6;

export function Sparkline({ samples }: SparklineProps) {
  if (samples.length < 2) {
    return (
      <div className="sparkline-empty">
        采集 2 个采样点后显示趋势
      </div>
    );
  }

  const values = samples.flatMap((sample) => [sample.blue, sample.green]);
  const min = Math.min(...values);
  const max = Math.max(...values);
  const range = max - min || 1;
  const stepX = (WIDTH - PADDING * 2) / (samples.length - 1);

  const toPoints = (key: 'blue' | 'green') =>
    samples
      .map((sample, index) => {
        const x = PADDING + index * stepX;
        const y = HEIGHT - PADDING - ((sample[key] - min) / range) * (HEIGHT - PADDING * 2);
        return `${x.toFixed(2)},${y.toFixed(2)}`;
      })
      .join(' ');

  return (
    <svg
      className="sparkline"
      viewBox={`0 0 ${WIDTH} ${HEIGHT}`}
      preserveAspectRatio="none"
      role="img"
      aria-label="蓝绿表行数趋势"
    >
      {[0.25, 0.5, 0.75].map((ratio) => (
        <line
          key={ratio}
          x1={PADDING}
          x2={WIDTH - PADDING}
          y1={PADDING + ratio * (HEIGHT - PADDING * 2)}
          y2={PADDING + ratio * (HEIGHT - PADDING * 2)}
          className="sparkline-grid"
        />
      ))}
      <polyline points={toPoints('blue')} className="sparkline-line sparkline-blue" />
      <polyline points={toPoints('green')} className="sparkline-line sparkline-green" />
    </svg>
  );
}
